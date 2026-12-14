package main

import (
	"sync"
	"time"
)

// 长任务进度：更新服务端、拉取安装包这类"要等一两分钟"的动作，
// 后台能实时看到卡在哪一步、下到了百分之多少，不用干等一个转圈。

type jobStage struct {
	Stage     string `json:"stage"`
	Label     string `json:"label"`
	Percent   int    `json:"percent"`
	Done      int64  `json:"done"`
	Total     int64  `json:"total"`
	Message   string `json:"message"`
	Error     string `json:"error"`
	Running   bool   `json:"running"`
	OK        bool   `json:"ok"`
	Version   string `json:"version"`
	StartedAt int64  `json:"started_at"`
}

type Job struct {
	mu sync.Mutex
	st jobStage
}

var (
	jobsMu sync.Mutex
	jobs   = map[string]*Job{}
)

func jobOf(name string) *Job {
	jobsMu.Lock()
	defer jobsMu.Unlock()
	j, found := jobs[name]
	if !found {
		j = &Job{}
		jobs[name] = j
	}
	return j
}

// beginJob 开一个新任务；上一个还在跑就返回 false，避免重复点
func beginJob(name, label string) bool {
	j := jobOf(name)
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.st.Running {
		return false
	}
	j.st = jobStage{
		Stage:     "start",
		Label:     label,
		Running:   true,
		Percent:   1,
		StartedAt: time.Now().Unix(),
	}
	return true
}

func (j *Job) set(stage, label string) {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.st.Stage = stage
	j.st.Label = label
}

func (j *Job) total(n int64) {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.st.Total = n
}

// add 累加已下载字节，顺便算百分比
func (j *Job) add(n int64) {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.st.Done += n
	if j.st.Total > 0 {
		p := int(j.st.Done * 100 / j.st.Total)
		if p > 99 {
			p = 99
		}
		if p > j.st.Percent {
			j.st.Percent = p
		}
	} else if j.st.Percent < 60 {
		j.st.Percent = 60
	}
}

func (j *Job) percent(p int) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if p > j.st.Percent {
		j.st.Percent = p
	}
}

func (j *Job) message(m string) {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.st.Message = m
}

func (j *Job) version(v string) {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.st.Version = v
}

func (j *Job) done(msg string) {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.st.Running = false
	j.st.OK = true
	j.st.Stage = "done"
	j.st.Label = msg
	j.st.Message = msg
	j.st.Percent = 100
}

func (j *Job) fail(err error) {
	j.mu.Lock()
	defer j.mu.Unlock()
	j.st.Running = false
	j.st.OK = false
	j.st.Stage = "error"
	if err != nil {
		j.st.Error = err.Error()
		j.st.Label = "失败：" + err.Error()
	}
}

func (j *Job) snapshot() jobStage {
	j.mu.Lock()
	defer j.mu.Unlock()
	return j.st
}

// 进度接口统一的返回结构
func jobView(name string) map[string]interface{} {
	st := jobOf(name).snapshot()
	return map[string]interface{}{
		"stage":      st.Stage,
		"label":      st.Label,
		"percent":    st.Percent,
		"done":       st.Done,
		"total":      st.Total,
		"message":    st.Message,
		"error":      st.Error,
		"running":    st.Running,
		"ok":         st.OK,
		"version":    st.Version,
		"started_at": st.StartedAt,
	}
}