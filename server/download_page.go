package main

import (
	"fmt"
	"html/template"
	"log"
	"net/http"
	"strings"
)

// 下载页。
//
// 数据全部来自后台"版本发布"那一套设置（release_version / release_date /
// release_notes / release_sha），页面在服务端直接渲染：管理员在后台发一版，
// 这个页面立刻跟着变，不需要再去别处改一次。
//
// 页面自带全部样式，不引用任何外部 CDN，断网也能打开。

type downloadView struct {
	Version   string
	Date      string
	Sha       string
	ShortSha  string
	SizeMB    string
	Notes     []string
	HasHosted bool
	APKPath   string
}

const downloadPageTpl = `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>萤讯 · 下载</title>
<meta name="theme-color" content="#06090F">
<style>
*{margin:0;padding:0;box-sizing:border-box}
body{
  background:#06090F;color:#EAF0F6;line-height:1.6;
  font-family:-apple-system,BlinkMacSystemFont,"PingFang SC","Microsoft YaHei",system-ui,sans-serif;
  -webkit-font-smoothing:antialiased;overflow-x:hidden;
}
body::before{
  content:"";position:fixed;inset:0;pointer-events:none;z-index:0;
  background:
    radial-gradient(680px 420px at 80% -8%,rgba(198,240,77,.17),transparent 62%),
    radial-gradient(560px 380px at 6% 22%,rgba(120,190,60,.08),transparent 60%),
    radial-gradient(760px 420px at 50% 106%,rgba(198,240,77,.07),transparent 60%);
}
.wrap{position:relative;z-index:1;max-width:720px;margin:0 auto;padding:0 20px 56px}
a{color:inherit;text-decoration:none}

.head{padding:38px 0 8px;display:flex;align-items:center;gap:11px}
.logo{
  width:34px;height:34px;border-radius:11px;flex:none;
  background:radial-gradient(circle at 34% 30%,#EAFFB8,#C6F04D 46%,#4F7A12 100%);
  box-shadow:0 0 20px rgba(198,240,77,.5),inset 0 0 6px rgba(255,255,255,.5);
}
.brand{font-size:17px;font-weight:700;letter-spacing:.5px}

.hero{padding:26px 0 4px}
h1{font-size:40px;line-height:1.12;font-weight:800;letter-spacing:-.6px}
h1 em{
  font-style:normal;
  background:linear-gradient(96deg,#F3FFCE,#C6F04D 58%,#7FAE1E);
  -webkit-background-clip:text;background-clip:text;color:transparent;
}
.lede{color:#8B98A8;font-size:15px;margin-top:14px;max-width:520px}

.card{
  margin-top:26px;border:1px solid rgba(198,240,77,.16);border-radius:20px;
  background:linear-gradient(180deg,rgba(198,240,77,.09),rgba(255,255,255,.022));
  padding:22px;
}
.verline{display:flex;align-items:center;gap:10px;flex-wrap:wrap}
.tag{
  font-size:11.5px;font-weight:800;color:#0A1204;background:#C6F04D;
  padding:4px 9px;border-radius:7px;letter-spacing:.6px;
}
.vname{font-size:17px;font-weight:700}
.vdate{margin-left:auto;font-size:12.5px;color:#8B98A8;font-variant-numeric:tabular-nums}
.meta{display:flex;gap:8px;flex-wrap:wrap;margin-top:14px}
.chip{
  font-size:12px;color:#9AA7B6;border:1px solid rgba(255,255,255,.09);
  background:rgba(255,255,255,.03);border-radius:8px;padding:4px 10px;
  font-family:ui-monospace,SFMono-Regular,Menlo,monospace;
}
.chip b{color:#EAF0F6;font-weight:600}

.btn{
  display:flex;align-items:center;justify-content:space-between;gap:10px;
  margin-top:20px;padding:15px 22px;border-radius:14px;
  background:linear-gradient(180deg,#D7FF70,#C6F04D);color:#0A1204;
  font-weight:800;font-size:16px;
  box-shadow:0 12px 30px rgba(198,240,77,.24),inset 0 1px 0 rgba(255,255,255,.6);
  transition:transform .16s ease,box-shadow .16s ease;
}
.btn:hover{transform:translateY(-2px);box-shadow:0 18px 38px rgba(198,240,77,.32)}
.btn small{font-weight:500;font-size:12.5px;opacity:.62}
.btn.ghost{
  background:rgba(255,255,255,.04);color:#EAF0F6;border:1px solid rgba(255,255,255,.1);
  box-shadow:none;font-weight:600;
}
.btn.ghost:hover{background:rgba(255,255,255,.07)}

.sec{margin-top:40px}
.sec h2{font-size:14px;letter-spacing:2px;text-transform:uppercase;color:#9BD32B;font-weight:700}
ul.notes{list-style:none;margin-top:14px;display:flex;flex-direction:column;gap:10px}
ul.notes li{display:flex;gap:10px;font-size:14.5px;color:#CBD5E1}
ul.notes li::before{
  content:"";flex:none;width:5px;height:5px;border-radius:50%;background:#C6F04D;
  margin-top:9px;box-shadow:0 0 8px rgba(198,240,77,.7);
}
.steps{margin-top:14px;border:1px solid rgba(255,255,255,.08);border-radius:18px;background:rgba(255,255,255,.03);padding:6px 18px}
.step{display:flex;gap:12px;padding:13px 0;border-bottom:1px dashed rgba(255,255,255,.07)}
.step:last-child{border-bottom:0}
.n{
  flex:none;width:22px;height:22px;border-radius:7px;display:grid;place-items:center;
  font-size:12px;font-weight:700;color:#C6F04D;background:rgba(198,240,77,.12);
  border:1px solid rgba(198,240,77,.18);margin-top:2px;
}
.step span.txt{font-size:14px;color:#CBD5E1}
.step span.txt small{display:block;color:#6B7787;font-size:12.5px;margin-top:2px}

.feats{margin-top:14px;display:grid;grid-template-columns:1fr 1fr;gap:10px}
.feat{border:1px solid rgba(255,255,255,.08);border-radius:14px;background:rgba(255,255,255,.028);padding:14px}
.feat b{font-size:14px;font-weight:700}
.feat p{font-size:12.5px;color:#8B98A8;margin-top:4px}

.foot{margin-top:42px;padding-top:20px;border-top:1px solid rgba(255,255,255,.06);
  display:flex;flex-wrap:wrap;gap:10px;justify-content:space-between;
  font-size:12.5px;color:#6B7787}
.foot a{color:#9BD32B}

@media(max-width:520px){
  h1{font-size:32px}
  .vdate{margin-left:0;width:100%}
  .feats{grid-template-columns:1fr}
  .wrap{padding:0 16px 44px}
}
</style>
</head>
<body>
<div class="wrap">

  <div class="head"><div class="logo"></div><div class="brand">萤讯</div></div>

  <div class="hero">
    <h1>把聊天<br><em>握在自己手里</em></h1>
    <p class="lede">自己服务器上的即时通讯 App：消息、语音通话、文件都走你自己的线路，顺带能和在意的人一起养一只萤火虫。</p>
  </div>

  <div class="card">
    <div class="verline">
      <span class="tag">最新版</span>
      <span class="vname">萤讯 {{if .Version}}{{.Version}}{{else}}0.1.0{{end}}</span>
      <span class="vdate">{{if .Date}}发布于 {{.Date}}{{end}}</span>
    </div>
    <div class="meta">
      {{if .SizeMB}}<span class="chip">包大小 <b>{{.SizeMB}}</b></span>{{end}}
      {{if .ShortSha}}<span class="chip">构建 <b>{{.ShortSha}}</b></span>{{end}}
      <span class="chip">Android 8.0+</span>
    </div>
    <a class="btn" href="{{.APKPath}}">
      <span>下载安卓版</span><small>{{if .SizeMB}}{{.SizeMB}} · APK{{else}}APK{{end}}</small>
    </a>
    <a class="btn ghost" href="#install"><span>怎么装？</span><small>四步</small></a>
  </div>

  {{if .Notes}}
  <div class="sec">
    <h2>本次更新</h2>
    <ul class="notes">
      {{range .Notes}}<li><span>{{.}}</span></li>{{end}}
    </ul>
  </div>
  {{end}}

  <div class="sec" id="install">
    <h2>安装</h2>
    <div class="steps">
      <div class="step"><span class="n">1</span><span class="txt">下载安装包<small>浏览器里直接下，文件约 {{if .SizeMB}}{{.SizeMB}}{{else}}20 MB{{end}}</small></span></div>
      <div class="step"><span class="n">2</span><span class="txt">允许安装未知来源<small>系统提示"禁止安装"时，去设置里打开这个开关</small></span></div>
      <div class="step"><span class="n">3</span><span class="txt">覆盖安装即可<small>签名一致，旧版本的数据和设置都会保留</small></span></div>
      <div class="step"><span class="n">4</span><span class="txt">登录并允许通知与麦克风<small>消息提醒和语音通话都靠这两个权限</small></span></div>
    </div>
  </div>

  <div class="sec">
    <h2>里面有什么</h2>
    <div class="feats">
      <div class="feat"><b>语音通话</b><p>点对点接通，接通瞬间铃声立刻切断。</p></div>
      <div class="feat"><b>一起养萤火虫</b><p>每个对话里住一只，说话喂食都会长大。</p></div>
      <div class="feat"><b>两个人的小游戏</b><p>双人跳绳，一个人掉下去另一个能拽回来。</p></div>
      <div class="feat"><b>拍一拍与表情</b><p>后缀自己写，消息上直接贴表情回应。</p></div>
      <div class="feat"><b>媒体直传存储</b><p>图片视频直传对象存储，不占服务器带宽。</p></div>
      <div class="feat"><b>自托管</b><p>账号、消息、文件全在你自己的机器上。</p></div>
    </div>
  </div>

  <div class="foot">
    <span>萤讯 · 自托管即时通讯</span>
    <span><a href="/admin">管理后台</a></span>
  </div>
</div>
</body>
</html>`

var downloadTmpl = template.Must(template.New("download").Parse(downloadPageTpl))

// 拼出页面需要的展示数据：后台发布过就用托管版本，没有就退回 GitHub 的固定地址
func (s *Server) downloadViewData() downloadView {
	v := downloadView{APKPath: "/download/yingxun.apk"}
	rel := s.hostedRelease()
	if rel != nil {
		v.HasHosted = true
		v.Version = rel.Version
		v.Date = rel.Date
		v.Sha = rel.Sha
		if len(rel.Sha) >= 7 {
			v.ShortSha = rel.Sha[:7]
		} else {
			v.ShortSha = rel.Sha
		}
		if rel.Size > 0 {
			v.SizeMB = formatMB(rel.Size)
		}
		v.Notes = rel.Notes
		return v
	}
	// 本机还没托管过安装包：至少把版本号显示出来，下载走 GitHub 固定直链
	v.Version = strings.TrimSpace(s.store.GetSetting("release_version"))
	return v
}

func formatMB(n int64) string {
	return fmt.Sprintf("%.1f MB", float64(n)/1024/1024)
}

// GET /download  下载页（数据来自后台的版本发布）
func (s *Server) handleDownloadPage(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	if err := downloadTmpl.Execute(w, s.downloadViewData()); err != nil {
		log.Printf("[下载页] 渲染失败：%v", err)
	}
}

// GET /api/v1/release  公开的版本信息（不需要登录）
//
// 独立下载页不放服务器上（国内服务器绑不了域名），页面和数据都在别处托管，
// 由一个定时任务拉这个接口刷新 release.json，页面只读同目录的 JSON。
// 所以这里放开 CORS，谁都能取。
func (s *Server) handlePublicRelease(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Access-Control-Allow-Origin", "*")
	w.Header().Set("Cache-Control", "no-store")
	v := s.downloadViewData()
	out := map[string]interface{}{
		"version": v.Version,
		"date":    v.Date,
		"sha":     v.Sha,
		"size":    0,
		"size_mb": v.SizeMB,
		"notes":   v.Notes,
		"apk":     v.APKPath,
		"hosted":  v.HasHosted,
		"via":     s.apkViaText(),
	}
	if rel := s.hostedRelease(); rel != nil {
		out["size"] = rel.Size
	}
	ok(w, out)
}

// 安装包到底在哪：本机磁盘，还是对象存储。
// 后台「安装包存储」配了 S3/COS 并且这一版确实推上去了，才算对象存储。
type apkLocationKind int

const (
	apkOnServer apkLocationKind = iota
	apkOnObject
)

func (s *Server) apkLocation() apkLocationKind {
	key := s.store.GetSetting("release_key")
	if key == "" || apkObj == nil || !apkObj.IsOn() {
		return apkOnServer
	}
	return apkOnObject
}

// 给下载页用的文案：从哪儿下的
func (s *Server) apkViaText() string {
	if s.apkLocation() == apkOnObject {
		return "object"
	}
	return "server"
}
