package core

import (
	"strconv"
	"testing"
)

func TestNativeReadScopesReuseCapacityAfterCompletion(t *testing.T) {
	engine := &nativeEngine{}
	active, finishActive, err := engine.beginRead(t.Context(), nativeInput{Session: "detail-active", Sequence: 1})
	if err != nil {
		t.Fatal(err)
	}
	defer finishActive()
	for index := range 256 {
		_, finish, err := engine.beginRead(t.Context(), nativeInput{Session: "detail-" + strconv.Itoa(index), Sequence: 1})
		if err != nil {
			t.Fatalf("详情 scope %d 启动失败：%v", index, err)
		}
		finish()
	}
	engine.cancelRead(nativeInput{Session: "detail-active", Sequence: 1})
	if active.Err() == nil {
		t.Fatal("活跃请求被逐出，无法取消")
	}
}
