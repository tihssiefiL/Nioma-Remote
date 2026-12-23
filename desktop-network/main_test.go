package main

import (
	"context"
	"encoding/json"
	"testing"
	"time"
)

func TestDirectDispatch(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	n := &network{ctx: ctx, queue: make(chan event, 1)}
	go func() {
		select {
		case e := <-n.queue:
			if c, ok := n.pending.Load(e.ID); ok {
				c.(chan reply) <- reply{e.ID, 200, e.Data}
			}
		case <-ctx.Done():
		}
	}()
	code, data, err := n.dispatch(ctx, "", []byte(`{"method":"hello"}`))
	if err != nil || code != 200 || !json.Valid(data) {
		t.Fatal(code, err)
	}
	if status, _, _ := n.dispatch(ctx, "", []byte("{")); status != 400 {
		t.Fatal(status)
	}
}

// The empty path is a real RPC route, not a missing field.
func TestRPCEventHasExplicitPath(t *testing.T) {
	data, err := json.Marshal(event{ID: 42, Path: "", Data: json.RawMessage(`{"method":"hello"}`)})
	var fields map[string]any
	if err != nil || json.Unmarshal(data, &fields) != nil || fields["path"] != "" {
		t.Fatalf("missing RPC path: %s", data)
	}
}
