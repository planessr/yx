package main

// 节日挂件：后台一键切换，所有在线用户通过长连接立刻收到，离线用户下次启动拉取。
// 头像挂件和 App 桌面图标都由客户端按 mode 本地切换，服务端只存一个开关值。

import (
	"encoding/json"
	"net/http"
	"strings"
)

const festivalSettingKey = "festival_mode"

// 空字符串表示关闭（恢复原样）
var festivalModeList = []string{
	"xmas",       // 圣诞节：圣诞帽
	"national",   // 国庆节：国旗
	"spring",     // 春节：红灯笼
	"newyear",    // 元旦跨年：金色烟花
	"midautumn",  // 中秋节：月亮玉兔
	"dragonboat", // 端午节：粽子
	"halloween",  // 万圣节：南瓜灯
	"valentine",  // 七夕情人节：爱心
	"children",   // 儿童节：气球
	"yuanxiao",   // 元宵节：汤圆
}

func validFestivalMode(v string) bool {
	if v == "" {
		return true
	}
	for _, m := range festivalModeList {
		if m == v {
			return true
		}
	}
	return false
}

func normFestivalMode(v string) string {
	v = strings.ToLower(strings.TrimSpace(v))
	if validFestivalMode(v) {
		return v
	}
	return ""
}

func (s *Store) FestivalMode() string {
	return normFestivalMode(s.SettingGet(festivalSettingKey, ""))
}

// 公开接口：客户端启动时（未登录也能调）拉取当前节日模式
func (s *Server) handleGetFestival(w http.ResponseWriter, r *http.Request) {
	ok(w, map[string]string{"mode": s.store.FestivalMode()})
}

func (s *Server) handleAdminGetFestival(w http.ResponseWriter, r *http.Request) {
	ok(w, map[string]string{"mode": s.store.FestivalMode()})
}

func (s *Server) handleAdminSetFestival(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Mode string `json:"mode"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		fail(w, 400, "参数不对")
		return
	}
	mode := strings.ToLower(strings.TrimSpace(req.Mode))
	if !validFestivalMode(mode) {
		fail(w, 400, "未知的节日类型")
		return
	}
	if err := s.store.SettingSet(festivalSettingKey, mode); err != nil {
		fail(w, 500, "保存失败")
		return
	}
	if s.hub != nil {
		s.hub.BroadcastAll(Event{
			Type: "festival",
			Data: map[string]interface{}{"mode": mode},
		})
	}
	ok(w, map[string]string{"mode": mode})
}
