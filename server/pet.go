package main

import (
	"net/http"
	"strconv"
	"strings"
	"time"
)

// 一起养萤火虫。
//
// 每个私聊里住着一只小萤火虫，两个人共养：说话、喂食、摸摸头、逗它玩，
// 都会给它攒成长值；长期不管它，心情会一点点掉下去，光就暗了。
// 数据按会话存一行，两个人共用，谁操作都算在一起。

const petMaxLevel = 8

// 每个等级需要的成长值，越往后越慢
func petStep(level int) int { return 120 + 60*(level-1) }

// 成长值换算成等级与当前进度
func petLevel(exp int) (level, cur, need int) {
	level = 1
	base := 0
	for {
		need = petStep(level)
		if level >= petMaxLevel || exp < base+need {
			cur = exp - base
			if cur < 0 {
				cur = 0
			}
			if cur > need {
				cur = need
			}
			return level, cur, need
		}
		base += need
		level++
	}
}

func petToday() string { return time.Now().Format("2006-01-02") }

func petYesterday() string {
	return time.Now().AddDate(0, 0, -1).Format("2006-01-02")
}

type Pet struct {
	ChatID    int64
	Name      string
	Exp       int
	Vibe      int
	Day       string
	FeedA     int
	FeedB     int
	PlayA     int
	PlayB     int
	DayMsg    int
	LastTouch int64
	LastCare  int64
	Streak    int
	LastDay   string
	CreatedAt int64
}

// 会话里两个成员谁是 a、谁是 b：按编号小的当 a，两个人算出来的结果一致
func (s *Store) petSlot(chatID, uid int64) (peer int64, isA bool, ok bool) {
	members, err := s.ChatMembers(chatID)
	if err != nil || len(members) != 2 {
		return 0, false, false
	}
	a, b := members[0], members[1]
	if a > b {
		a, b = b, a
	}
	if uid == a {
		return b, true, true
	}
	if uid == b {
		return a, false, true
	}
	return 0, false, false
}

func (s *Store) getPet(chatID int64) (*Pet, error) {
	row := s.db.QueryRow(`SELECT chat_id,name,exp,vibe,day,feed_a,feed_b,play_a,play_b,day_msg,
		last_touch,last_care,streak,last_day,created_at FROM pets WHERE chat_id=?`, chatID)
	var p Pet
	err := row.Scan(&p.ChatID, &p.Name, &p.Exp, &p.Vibe, &p.Day, &p.FeedA, &p.FeedB,
		&p.PlayA, &p.PlayB, &p.DayMsg, &p.LastTouch, &p.LastCare, &p.Streak, &p.LastDay, &p.CreatedAt)
	if err != nil {
		return nil, err
	}
	return &p, nil
}

// 取这只萤火虫；没有就生一只。顺带处理跨天与心情衰减。
func (s *Store) petOf(chatID int64) (*Pet, error) {
	p, err := s.getPet(chatID)
	if err != nil {
		now := nowMS()
		_, ierr := s.db.Exec(`INSERT OR IGNORE INTO pets(chat_id,name,exp,vibe,day,last_day,streak,created_at,last_care)
			VALUES(?,?,?,?,?,?,?,?,?)`, chatID, "小萤", 0, 72, petToday(), petToday(), 1, now, now)
		if ierr != nil {
			return nil, ierr
		}
		p, err = s.getPet(chatID)
		if err != nil {
			return nil, err
		}
	}
	today := petToday()
	changed := false

	// 跨天：每日次数清零，连续照料天数按昨天有没有来算
	if p.Day != today {
		if p.LastDay == petYesterday() {
			p.Streak++
		} else if p.LastDay != today {
			p.Streak = 1
		}
		p.Day = today
		p.LastDay = today
		p.FeedA, p.FeedB, p.PlayA, p.PlayB, p.DayMsg = 0, 0, 0, 0, 0
		changed = true
	}

	// 心情：没人理它，每 3 小时掉一点，最低到 12 不归零
	if p.LastCare > 0 {
		hours := int((nowMS() - p.LastCare) / 3600000)
		if hours > 0 {
			decay := hours / 3
			if decay > 0 && p.Vibe-decay >= 12 {
				p.Vibe -= decay
				p.LastCare = nowMS()
				changed = true
			}
		}
	}
	if p.Vibe > 100 {
		p.Vibe = 100
	}
	if changed {
		_, _ = s.db.Exec(`UPDATE pets SET day=?,feed_a=?,feed_b=?,play_a=?,play_b=?,day_msg=?,
			last_day=?,streak=?,vibe=?,last_care=? WHERE chat_id=?`,
			p.Day, p.FeedA, p.FeedB, p.PlayA, p.PlayB, p.DayMsg,
			p.LastDay, p.Streak, p.Vibe, p.LastCare, p.ChatID)
	}
	return p, nil
}

func (s *Store) savePet(p *Pet) error {
	_, err := s.db.Exec(`UPDATE pets SET name=?,exp=?,vibe=?,day=?,feed_a=?,feed_b=?,play_a=?,play_b=?,
		day_msg=?,last_touch=?,last_care=?,streak=?,last_day=? WHERE chat_id=?`,
		p.Name, p.Exp, p.Vibe, p.Day, p.FeedA, p.FeedB, p.PlayA, p.PlayB,
		p.DayMsg, p.LastTouch, p.LastCare, p.Streak, p.LastDay, p.ChatID)
	return err
}

// 说话也算陪它：每条消息给一点成长，一天最多 40 点，刷屏也刷不出花来
func (s *Store) petMessageExp(chatID int64) {
	p, err := s.petOf(chatID)
	if err != nil || p.DayMsg >= 40 {
		return
	}
	p.Exp++
	p.DayMsg++
	p.Vibe += 1
	if p.Vibe > 100 {
		p.Vibe = 100
	}
	p.LastCare = nowMS()
	_ = s.savePet(p)
}

// ---------------- 对外 ----------------

type PetDTO struct {
	ChatID      int64  `json:"chat_id"`
	Name        string `json:"name"`
	Exp         int    `json:"exp"`
	Level       int    `json:"level"`
	Cur         int    `json:"cur"`
	Need        int    `json:"need"`
	Vibe        int    `json:"vibe"`
	Streak      int    `json:"streak"`
	Days        int    `json:"days"`
	FeedsLeft   int    `json:"feeds_left"`
	PlaysLeft   int    `json:"plays_left"`
	CanTouch    bool   `json:"can_touch"`
	TouchLeftMs int64  `json:"touch_left_ms"`
	Gain        int    `json:"gain"`
	Stage       string `json:"stage"`
}

func petStage(level int) string {
	switch {
	case level >= 8:
		return "星萤"
	case level >= 6:
		return "大萤"
	case level >= 4:
		return "亮萤"
	case level >= 2:
		return "小萤"
	default:
		return "萤火"
	}
}

func (s *Server) petDTO(p *Pet, uid int64, gain int) PetDTO {
	lv, cur, need := petLevel(p.Exp)
	d := PetDTO{
		ChatID: p.ChatID, Name: p.Name, Exp: p.Exp, Level: lv, Cur: cur, Need: need,
		Vibe: p.Vibe, Streak: p.Streak, Gain: gain, Stage: petStage(lv),
	}
	if p.CreatedAt > 0 {
		d.Days = int((nowMS()-p.CreatedAt)/86400000) + 1
	} else {
		d.Days = 1
	}
	_, isA, _ := s.store.petSlot(p.ChatID, uid)
	if isA {
		d.FeedsLeft = maxInt(0, 3-p.FeedA)
		d.PlaysLeft = maxInt(0, 2-p.PlayA)
	} else {
		d.FeedsLeft = maxInt(0, 3-p.FeedB)
		d.PlaysLeft = maxInt(0, 2-p.PlayB)
	}
	left := p.LastTouch + 20*60000 - nowMS()
	if left < 0 {
		left = 0
	}
	d.TouchLeftMs = left
	d.CanTouch = left == 0
	return d
}

func maxInt(a, b int) int {
	if a > b {
		return a
	}
	return b
}

// 只有私聊才有萤火虫，公告频道、群聊一律没有
func (s *Server) petChat(w http.ResponseWriter, r *http.Request) (int64, int64, bool) {
	chatID := chatIDFromPath(r)
	me := uid(r)
	if chatID == 0 {
		fail(w, 400, "会话不对")
		return 0, 0, false
	}
	if !s.store.IsMember(chatID, me) {
		fail(w, 403, "无权访问该会话")
		return 0, 0, false
	}
	if _, _, ok := s.store.petSlot(chatID, me); !ok {
		fail(w, 400, "这个会话里没有萤火虫")
		return 0, 0, false
	}
	return chatID, me, true
}

func (s *Server) handleGetPet(w http.ResponseWriter, r *http.Request) {
	chatID, me, ok2 := s.petChat(w, r)
	if !ok2 {
		return
	}
	p, err := s.store.petOf(chatID)
	if err != nil {
		fail(w, 500, "读取失败")
		return
	}
	ok(w, s.petDTO(p, me, 0))
}

func (s *Server) handlePetAction(w http.ResponseWriter, r *http.Request) {
	chatID, me, ok2 := s.petChat(w, r)
	if !ok2 {
		return
	}
	var req struct {
		Kind string `json:"kind"`
	}
	if decode(r, &req) != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	p, err := s.store.petOf(chatID)
	if err != nil {
		fail(w, 500, "读取失败")
		return
	}
	_, isA, _ := s.store.petSlot(chatID, me)
	gain := 0

	switch strings.TrimSpace(req.Kind) {
	case "feed":
		if isA {
			if p.FeedA >= 3 {
				fail(w, 409, "今天已经喂过三次了，明天再来")
				return
			}
			p.FeedA++
		} else {
			if p.FeedB >= 3 {
				fail(w, 409, "今天已经喂过三次了，明天再来")
				return
			}
			p.FeedB++
		}
		gain = 9
		p.Vibe += 10

	case "touch":
		if p.LastTouch+20*60000 > nowMS() {
			left := (p.LastTouch + 20*60000 - nowMS()) / 1000
			fail(w, 409, "它刚被摸过，"+strconv.FormatInt(left, 10)+" 秒后再来")
			return
		}
		p.LastTouch = nowMS()
		gain = 2
		p.Vibe += 4

	case "play":
		if isA {
			if p.PlayA >= 2 {
				fail(w, 409, "今天玩够了，它也累了")
				return
			}
			p.PlayA++
		} else {
			if p.PlayB >= 2 {
				fail(w, 409, "今天玩够了，它也累了")
				return
			}
			p.PlayB++
		}
		gain = 6
		p.Vibe += 8

	default:
		fail(w, 400, "不认识这个动作")
		return
	}

	p.Exp += gain
	if p.Vibe > 100 {
		p.Vibe = 100
	}
	if p.Vibe < 0 {
		p.Vibe = 0
	}
	p.LastCare = nowMS()
	if err := s.store.savePet(p); err != nil {
		fail(w, 500, "保存失败")
		return
	}

	dto := s.petDTO(p, me, gain)
	// 另一半开着页面的话，也跟着动一下
	s.hub.BroadcastChat(chatID, Event{Type: "pet", Data: map[string]interface{}{
		"chat_id": chatID,
		"from":    me,
		"exp":     dto.Exp,
		"level":   dto.Level,
		"vibe":    dto.Vibe,
		"name":    dto.Name,
		"streak":  dto.Streak,
		"gain":    gain,
	}}, 0)
	ok(w, dto)
}

func (s *Server) handlePetName(w http.ResponseWriter, r *http.Request) {
	chatID, me, ok2 := s.petChat(w, r)
	if !ok2 {
		return
	}
	var req struct {
		Name string `json:"name"`
	}
	if decode(r, &req) != nil {
		fail(w, 400, "请求格式错误")
		return
	}
	name := strings.TrimSpace(req.Name)
	if n := len([]rune(name)); n == 0 || n > 8 {
		fail(w, 400, "名字 1 到 8 个字")
		return
	}
	p, err := s.store.petOf(chatID)
	if err != nil {
		fail(w, 500, "读取失败")
		return
	}
	p.Name = name
	if err := s.store.savePet(p); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	dto := s.petDTO(p, me, 0)
	s.hub.BroadcastChat(chatID, Event{Type: "pet", Data: map[string]interface{}{
		"chat_id": chatID,
		"from":    me,
		"exp":     dto.Exp,
		"level":   dto.Level,
		"vibe":    dto.Vibe,
		"name":    dto.Name,
		"streak":  dto.Streak,
		"gain":    0,
	}}, 0)
	ok(w, dto)
}