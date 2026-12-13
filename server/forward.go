package main

import (
	"log"
	"net/http"
	"strconv"
)

// 转发一条消息到一个或多个会话。
// 附件不重新上传：把 media_files 里那条记录复制一份挂到目标会话，
// 磁盘上还是同一个文件，各会话的下载鉴权各自成立。
//
// POST /api/v1/messages/{id}/forward  {"chat_ids":[2,5]}
func (s *Server) handleForwardMessage(w http.ResponseWriter, r *http.Request) {
	me := uid(r)
	msgID, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil || msgID <= 0 {
		fail(w, 400, "参数不对")
		return
	}
	src, err := s.store.GetMessageByID(msgID)
	if err != nil || src.Deleted {
		fail(w, 404, "这条消息已经不在了")
		return
	}
	if src.ChatID == 0 || !s.store.IsMember(src.ChatID, me) {
		fail(w, 403, "无权转发这条消息")
		return
	}

	var req struct {
		ChatIDs []int64 `json:"chat_ids"`
	}
	if err := decode(r, &req); err != nil || len(req.ChatIDs) == 0 {
		fail(w, 400, "请选择要转发到哪个对话")
		return
	}
	if len(req.ChatIDs) > 20 {
		req.ChatIDs = req.ChatIDs[:20]
	}

	// 源附件（图片/视频/文件/语音）先取出来，后面每个会话复制一份
	var srcFile *MediaFile
	var srcThumb *MediaFile
	if src.Media != nil && src.Media.ID > 0 {
		if f, err := s.store.GetMediaFile(src.Media.ID); err == nil && f.DeletedAt == 0 {
			srcFile = f
		}
		if src.Media.ThumbID > 0 {
			if f, err := s.store.GetMediaFile(src.Media.ThumbID); err == nil && f.DeletedAt == 0 {
				srcThumb = f
			}
		}
	}
	// 附件已经没了（过期清理），就别转发一条空消息
	isMedia := src.Type == "image" || src.Type == "video" || src.Type == "file" || src.Type == "audio"
	if isMedia && srcFile == nil {
		fail(w, 410, "这条消息的附件已经被清理，转发不了")
		return
	}

	sent := 0
	skipped := make([]int64, 0, len(req.ChatIDs))
	seen := map[int64]bool{}
	for _, cid := range req.ChatIDs {
		if cid <= 0 || seen[cid] {
			continue
		}
		seen[cid] = true
		if !s.store.IsMember(cid, me) {
			skipped = append(skipped, cid)
			continue
		}
		// 公告频道只有管理员能往里发
		if s.store.IsBroadcastChat(cid) && !s.store.IsAdminUser(me) {
			skipped = append(skipped, cid)
			continue
		}
		// 私聊：被拉黑或已经不是好友，发不出去
		if peer, ok := s.store.DirectPeer(cid, me); ok {
			if s.store.IsBlocked(me, peer) || !s.store.IsFriend(me, peer) {
				skipped = append(skipped, cid)
				continue
			}
		}
		_ = s.store.UnhideChat(cid)

		var media *Media
		if srcFile != nil && src.Media != nil {
			media = &Media{Size: src.Media.Size, Width: src.Media.Width, Height: src.Media.Height,
				Duration: src.Media.Duration, Original: src.Media.Original}
		}
		clientID := "f" + strconv.FormatInt(nowMS(), 10) + "-" + strconv.FormatInt(cid, 10)
		msg, err := s.store.InsertMessage(cid, me, clientID, src.Type, src.Text, 0, media)
		if err != nil {
			log.Printf("[转发] 写库失败 chat=%d：%v", cid, err)
			skipped = append(skipped, cid)
			continue
		}
		if srcFile != nil && src.Media != nil {
			newID, err := s.store.CloneMediaFile(srcFile, cid, msg.ID, me)
			if err != nil {
				log.Printf("[转发] 复制附件失败 #%d：%v", srcFile.ID, err)
			} else {
				var newThumb int64
				if srcThumb != nil {
					if t, terr := s.store.CloneMediaFile(srcThumb, cid, msg.ID, me); terr == nil {
						newThumb = t
					}
				}
				_ = s.store.ReplaceMessageMedia(msg.ID, newID, srcFile.Size, src.Media.Duration,
					src.Media.Width, src.Media.Height, src.Media.Original)
				_, _ = s.store.db.Exec(`UPDATE messages SET media_url='', media_name=? WHERE id=?`,
					srcFile.Name, msg.ID)
				if srcFile.Name == "" && src.Media.Name != "" {
					_, _ = s.store.db.Exec(`UPDATE messages SET media_name=? WHERE id=?`, src.Media.Name, msg.ID)
				}
				if newThumb > 0 {
					_, _ = s.store.db.Exec(`UPDATE messages SET media_thumb_id=? WHERE id=?`, newThumb, msg.ID)
				}
			}
		}
		// 重新读一遍，拿到带附件编号的完整消息推给客户端
		full, err := s.store.GetMessageByID(msg.ID)
		if err != nil {
			full = msg
		}
		if u, err := s.store.GetUserByID(me); err == nil {
			full.SenderNickname = u.Nickname
			full.SenderAvatar = u.Avatar
		}
		s.hub.BroadcastChat(cid, Event{Type: "message.new", Data: full}, 0)
		sent++
	}

	if sent == 0 {
		fail(w, 403, "选中的对话都转发不了")
		return
	}
	ok(w, map[string]interface{}{"sent": sent, "skipped": skipped})
}
