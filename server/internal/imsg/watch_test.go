package imsg

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"testing"
	"time"
)

func TestReadOnlyWatchCancellation(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	count := 0
	err = Watch(ctx, []string{exe, "-test.run=^TestHelperProcess$", "--", "normal"}, 0, func(raw json.RawMessage) error {
		var m map[string]any
		if json.Unmarshal(raw, &m) != nil || m["text"] != "synthetic" {
			t.Fatal(string(raw))
		}
		count++
		cancel()
		return nil
	})
	if !errors.Is(err, context.Canceled) || count != 1 {
		t.Fatal(err, count)
	}
}
