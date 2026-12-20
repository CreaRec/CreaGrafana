//go:build ignore

// Renders crea_telegram.message with Alertmanager-compatible funcs and checks
// contracts that grep alone cannot prove (B=0, raw "{{" guard, resolved where).
//
// Usage (from repo root):
//   python3 -c '...' | go run scripts/test_telegram_template.go
// Stdin must be the raw Go template body (crea_telegram.* defines).
package main

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"regexp"
	"strings"
	"text/template"
)

type alert struct {
	Status      string
	Labels      map[string]string
	Annotations map[string]string
	Values      map[string]float64
}

type alerts []alert

func (a alerts) Firing() []alert {
	var out []alert
	for _, x := range a {
		if x.Status == "firing" {
			out = append(out, x)
		}
	}
	return out
}

func (a alerts) Resolved() []alert {
	var out []alert
	for _, x := range a {
		if x.Status == "resolved" {
			out = append(out, x)
		}
	}
	return out
}

type data struct {
	Alerts alerts
}

var funcs = template.FuncMap{
	"toUpper":   strings.ToUpper,
	"toLower":   strings.ToLower,
	"title":     strings.Title,
	"trimSpace": strings.TrimSpace,
	"join": func(sep string, s []string) string {
		return strings.Join(s, sep)
	},
	"match": regexp.MatchString,
	"reReplaceAll": func(pattern, repl, text string) string {
		return regexp.MustCompile(pattern).ReplaceAllString(text, repl)
	},
	"stringSlice": func(s ...string) []string { return s },
}

func main() {
	bodyBytes, err := io.ReadAll(os.Stdin)
	if err != nil {
		fail(err)
	}
	body := string(bodyBytes)
	if !strings.Contains(body, `define "crea_telegram.message"`) {
		fail(fmt.Errorf("stdin is not a crea_telegram template body"))
	}
	tmpl, err := template.New("root").Funcs(funcs).Parse(body)
	if err != nil {
		fail(fmt.Errorf("parse template: %w", err))
	}

	cases := []struct {
		name string
		data data
		want []string
		deny []string
	}{
		{
			name: "B=0 renders 0 not nd",
			data: data{Alerts: alerts{{
				Status:      "firing",
				Labels:      map[string]string{"alertname": "Key container frequent restarts", "host": "debian-server", "container": "qbittorrent"},
				Annotations: map[string]string{},
				Values:      map[string]float64{"B": 0},
			}}},
			want: []string{"🔥 Key container frequent restarts", "Сейчас: 0", "debian-server qbittorrent"},
			deny: []string{"н/д", "{{"},
		},
		{
			name: "raw humanizeDuration value_display never emitted",
			data: data{Alerts: alerts{{
				Status: "firing",
				Labels: map[string]string{"alertname": "Media USB metrics stale (> 10m)", "host": "debian-server"},
				Annotations: map[string]string{
					"value_format":         "duration",
					"value_display":        "{{ humanizeDuration $values.B.Value }}",
					"grafana_state_reason": "Error",
				},
				Values: map[string]float64{},
			}}},
			want: []string{"🔥 Media USB metrics stale (> 10m)", "Ошибка запроса метрик"},
			deny: []string{"humanizeDuration", "{{", "н/д", "Сейчас:"},
		},
		{
			name: "resolved omits nd and includes where",
			data: data{Alerts: alerts{{
				Status:      "resolved",
				Labels:      map[string]string{"alertname": "Key container frequent restarts", "host": "debian-server", "container": "alloy"},
				Annotations: map[string]string{"value_display": "{{ humanizeDuration $values.B.Value }}"},
				Values:      map[string]float64{},
			}}},
			want: []string{"✅ Норма: Key container frequent restarts", "debian-server alloy"},
			deny: []string{"н/д", "сейчас", "{{", "Сейчас:"},
		},
		{
			name: "duration day keeps minutes in Russian",
			data: data{Alerts: alerts{{
				Status: "firing",
				Labels: map[string]string{"alertname": "Media USB metrics stale (> 10m)", "host": "debian-server"},
				Annotations: map[string]string{
					"value_format":  "duration",
					"value_display": "1d 2h 3m 4s",
				},
				Values: map[string]float64{"B": 93784},
			}}},
			want: []string{"Сейчас: 1 д 2 ч 3 мин"},
			deny: []string{"н/д", "{{", "1d", "3m"},
		},
		{
			name: "nodata status without value",
			data: data{Alerts: alerts{{
				Status: "firing",
				Labels: map[string]string{"alertname": "Server health metrics stale (> 10m)", "host": "debian-server"},
				Annotations: map[string]string{
					"value_format":         "duration",
					"value_display":        "{{ humanizeDuration $values.B.Value }}",
					"grafana_state_reason": "NoData",
				},
				Values: map[string]float64{},
			}}},
			want: []string{"Нет данных от метрик"},
			deny: []string{"н/д", "{{", "Сейчас:"},
		},
		{
			name: "cert unit spaced day",
			data: data{Alerts: alerts{{
				Status: "firing",
				Labels: map[string]string{"alertname": "movies.crearec.app TLS cert expiring", "host": "debian-server", "target": "movies.crearec.app"},
				Annotations: map[string]string{"value_unit": " д"},
				Values:      map[string]float64{"B": 12},
			}}},
			want: []string{"Сейчас: 12 д", "debian-server movies.crearec.app"},
			deny: []string{"12d", "н/д"},
		},
	}

	for _, tc := range cases {
		var buf bytes.Buffer
		if err := tmpl.ExecuteTemplate(&buf, "crea_telegram.message", tc.data); err != nil {
			fail(fmt.Errorf("%s: execute: %w", tc.name, err))
		}
		out := buf.String()
		for _, w := range tc.want {
			if !strings.Contains(out, w) {
				fail(fmt.Errorf("%s: missing %q in output:\n%s", tc.name, w, out))
			}
		}
		for _, d := range tc.deny {
			if strings.Contains(out, d) {
				fail(fmt.Errorf("%s: forbidden %q in output:\n%s", tc.name, d, out))
			}
		}
		fmt.Printf("ok: %s\n", tc.name)
	}
}

func fail(err error) {
	fmt.Fprintf(os.Stderr, "test_telegram_template: %v\n", err)
	os.Exit(1)
}
