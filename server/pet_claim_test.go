package main

import (
	"path/filepath"
	"testing"
	"time"
)

// 连续聊天：每天双方都发过才算一天；断一天就重来
func TestChatStreakDays(t *testing.T) {
	st, err := OpenStore(filepath.Join(t.TempDir(), "t.db"))
	if err != nil {
		t.Fatalf("打开库失败: %v", err)
	}
	chatID := int64(1)
	now := nowMS()
	day := int64(86400000)

	// 今天、昨天：双方各一条；前天：同一人两条（不算）
	for _, d := range []int64{0, 1} {
		for _, uid := range []int64{11, 22} {
			if _, err := st.db.Exec(`INSERT INTO messages(chat_id,sender_id,type,text,created_at)
				VALUES(?,?,?,?,?)`, chatID, uid, "text", "x", now-d*day); err != nil {
				t.Fatalf("插消息失败: %v", err)
			}
		}
	}
	for _, i := range []int{0, 1} {
		if _, err := st.db.Exec(`INSERT INTO messages(chat_id,sender_id,type,text,created_at)
			VALUES(?,?,?,?,?)`, chatID, 11, "text", "x", now-2*day+int64(i)*1000); err != nil {
			t.Fatalf("插消息失败: %v", err)
		}
	}
	if got := st.chatStreakDays(chatID); got != 2 {
		t.Fatalf("连续天数应为 2，实际 %d", got)
	}

	// 前天也双方开口，就够 3 天
	if _, err := st.db.Exec(`INSERT INTO messages(chat_id,sender_id,type,text,created_at)
		VALUES(?,?,?,?,?)`, chatID, 22, "text", "x", now-2*day+2000); err != nil {
		t.Fatalf("插消息失败: %v", err)
	}
	if got := st.chatStreakDays(chatID); got != 3 {
		t.Fatalf("连续天数应为 3，实际 %d", got)
	}
}

// 领养：申请 -> 对方同意之前不算领养
func TestPetClaimState(t *testing.T) {
	st, err := OpenStore(filepath.Join(t.TempDir(), "t.db"))
	if err != nil {
		t.Fatalf("打开库失败: %v", err)
	}
	p, err := st.petOf(7)
	if err != nil {
		t.Fatalf("建宠物失败: %v", err)
	}
	if p.ClaimState != 0 {
		t.Fatalf("新会话默认未领养，实际 %d", p.ClaimState)
	}
	p.ClaimState, p.ClaimBy = 1, 11
	if err := st.savePetClaim(p); err != nil {
		t.Fatalf("存领养状态失败: %v", err)
	}
	got, _ := st.getPet(7)
	if got.ClaimState != 1 || got.ClaimBy != 11 {
		t.Fatalf("申请状态没存住: %+v", got)
	}
	_ = time.Now
}
