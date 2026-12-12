package main

import (
	"bytes"
	"context"
	"encoding/json"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func get(h http.Handler, path, token string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodGet, path, nil)
	req.Header.Set("X-Demo-Token", token)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

func TestEndpoints(t *testing.T) {
	h := newHandler(config{demoToken: "secret"}, slog.New(slog.DiscardHandler))
	tests := []struct {
		name, path, token string
		status            int
		body              string
	}{
		{"root", "/", "", 200, `{"message":"Hello from DevOps Task!","status":"running","version":"dev"}`},
		{"health", "/health", "", 200, `{"status":"ok"}`},
		{"unknown path", "/nope", "", 404, "404 page not found"},
		{"demo error", "/demo/error", "secret", 500, `{"error":"demo error"}`},
		{"demo error, wrong token", "/demo/error", "wrong", 401, `{"error":"invalid token"}`},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			rec := get(h, tt.path, tt.token)
			if rec.Code != tt.status {
				t.Errorf("status = %d, want %d", rec.Code, tt.status)
			}
			if got := strings.TrimSpace(rec.Body.String()); got != tt.body {
				t.Errorf("body = %s, want %s", got, tt.body)
			}
		})
	}
}

func TestDemoEndpointIsOffByDefault(t *testing.T) {
	h := newHandler(config{}, slog.New(slog.DiscardHandler))
	if code := get(h, "/demo/error", "").Code; code != 404 {
		t.Errorf("status = %d, want 404", code)
	}
}

func TestMetrics(t *testing.T) {
	h := newHandler(config{demoToken: "secret", environment: "test"}, slog.New(slog.DiscardHandler))
	get(h, "/", "")
	get(h, "/demo/error", "secret")
	get(h, "/random-1", "")
	get(h, "/random-2", "")

	body := get(h, "/metrics", "").Body.String()
	for _, want := range []string{
		`http_requests_total{method="GET",path="/",status="200"} 1`,
		`http_errors_total{method="GET",path="/demo/error"} 1`,
		`http_request_duration_seconds_count{method="GET",path="/"} 1`,
		`http_requests_total{method="other",path="other",status="404"} 2`,
		`app_info{environment="test",version="dev"} 1`,
	} {
		if !strings.Contains(body, want) {
			t.Errorf("metrics do not contain %s", want)
		}
	}
}

func TestAccessLogIsJSON(t *testing.T) {
	var buf bytes.Buffer
	h := newHandler(config{demoToken: "secret"}, slog.New(slog.NewJSONHandler(&buf, nil)))
	get(h, "/health", "") // debug level, must not be logged at info
	get(h, "/demo/error", "secret")

	var line map[string]any
	if err := json.Unmarshal(buf.Bytes(), &line); err != nil {
		t.Fatalf("expected exactly one JSON log line, got %q: %v", buf.String(), err)
	}
	if line["level"] != "ERROR" || line["path"] != "/demo/error" || line["status"] != float64(500) {
		t.Errorf("unexpected log line: %v", line)
	}
}

func TestLoadConfig(t *testing.T) {
	t.Setenv("PORT", "9000")
	t.Setenv("LOG_LEVEL", "debug")
	t.Setenv("APP_ENV", "staging")
	cfg, err := loadConfig()
	if err != nil || cfg.port != "9000" || cfg.logLevel != slog.LevelDebug || cfg.environment != "staging" {
		t.Errorf("unexpected config %+v, error %v", cfg, err)
	}
	for key, bad := range map[string]string{"PORT": "abc", "LOG_LEVEL": "loud", "SHUTDOWN_TIMEOUT": "soon"} {
		t.Run("invalid "+key, func(t *testing.T) {
			t.Setenv(key, bad)
			if _, err := loadConfig(); err == nil {
				t.Errorf("%s=%s was accepted", key, bad)
			}
		})
	}
}

func TestRunServesThenShutsDown(t *testing.T) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	_, port, _ := net.SplitHostPort(l.Addr().String())
	_ = l.Close()

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan error, 1)
	go func() {
		done <- run(ctx, config{port: port, shutdownTimeout: time.Second}, slog.New(slog.DiscardHandler))
	}()

	for i := 0; healthcheck(port) != nil; i++ {
		if i == 50 {
			t.Fatal("server did not become healthy")
		}
		time.Sleep(20 * time.Millisecond)
	}
	cancel() // same path as SIGTERM
	if err := <-done; err != nil {
		t.Errorf("shutdown returned %v", err)
	}
	if healthcheck(port) == nil {
		t.Error("server still answers after shutdown")
	}
}
