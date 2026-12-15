package main

import (
	"bytes"
	"os"
	"testing"
)

// 页面必须能带着真实字段渲染出来：模板里少一个占位符，
// 线上就是一张白页，手机那边只会看到"下载不了"。
func TestDownloadPageRender(t *testing.T) {
	v := downloadView{
		Version: "952f2c8", Date: "2026-12-16 03:05", Sha: "952f2c87347f6039a5dc01df3298d68f88258cf8",
		ShortSha: "952f2c8", SizeMB: "19.5 MB", HasHosted: true, APKPath: "/download/yingxun.apk",
		Notes: []string{
			"提示音：新增微信风通知音、发送音、来电铃声",
			"来电接通后铃声立即切断，不再卡住",
			"一起养萤火虫：五个成长形态",
		},
	}
	var buf bytes.Buffer
	if err := downloadTmpl.Execute(&buf, v); err != nil {
		t.Fatalf("渲染失败：%v", err)
	}
	out := buf.String()
	for _, want := range []string{"952f2c8", "19.5 MB", "/download/yingxun.apk", "微信风通知音"} {
		if !bytes.Contains([]byte(out), []byte(want)) {
			t.Fatalf("页面里没有 %q", want)
		}
	}
	if testing.Short() {
		return
	}
	_ = os.WriteFile("/tmp/download_preview.html", buf.Bytes(), 0o644)
}
