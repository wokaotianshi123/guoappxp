package core

import (
	"testing"
)

// 已下载完成的任务不该继续占下载队列名额。
// 以前 unarchivedCountLocked 把 completed 也算进去，导致没有正在下载的
// 任务时仍然提示「下载记录已满」（#303）。
func TestUnarchivedCountSkipsCompletedJobs(t *testing.T) {
	manager := &nativeDownloads{jobs: map[string]*nativeDownloadRecord{}}
	manager.jobs["a"] = &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: "a", State: "completed"}}
	manager.jobs["b"] = &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: "b", State: "completed"}}
	manager.jobs["c"] = &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: "c", State: "downloading"}}
	manager.jobs["d"] = &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: "d", State: "queued"}}

	if got := manager.unarchivedCountLocked(); got != 2 {
		t.Fatalf("已完成任务不应占名额：got %d, want 2", got)
	}
}

// 归档任务同样不占名额。
func TestUnarchivedCountSkipsArchivedJobs(t *testing.T) {
	manager := &nativeDownloads{jobs: map[string]*nativeDownloadRecord{}}
	manager.jobs["a"] = &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: "a", State: "downloading", Archived: true}}
	manager.jobs["b"] = &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: "b", State: "queued"}}

	if got := manager.unarchivedCountLocked(); got != 1 {
		t.Fatalf("归档任务不应占名额：got %d, want 1", got)
	}
}

// 全是已完成任务时名额应当为 0，能继续加新任务。
func TestUnarchivedCountAllCompleted(t *testing.T) {
	manager := &nativeDownloads{jobs: map[string]*nativeDownloadRecord{}}
	for _, id := range []string{"a", "b", "c"} {
		manager.jobs[id] = &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: id, State: "completed"}}
	}
	if got := manager.unarchivedCountLocked(); got != 0 {
		t.Fatalf("全是已完成任务时名额应为 0：got %d", got)
	}
}

// 下载索引体积上限放宽到 96MB，旧版 32MB 索引仍能正常读取。
func TestDownloadIndexLimitAllowsLegacySizes(t *testing.T) {
	if nativeDownloadIndexLimit < 64<<20 {
		t.Fatalf("索引上限太小：%d", nativeDownloadIndexLimit)
	}
	// 32MB（旧上限）必须落在新上限之内，保证旧索引读得进来。
	if int64(32<<20) >= nativeDownloadIndexLimit {
		t.Fatal("旧版 32MB 索引会被新上限拒绝")
	}
}
