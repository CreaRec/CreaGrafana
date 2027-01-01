//go:build ignore

// Renders crea_ha.message / crea_ha.title with Alertmanager-compatible funcs
// and checks contracts that grep alone cannot prove (B=0, raw "{{" guard,
// resolved where).
//
// Usage (from repo root):
//   python3 -c '...' | go run scripts/test_ha_template.go
// Stdin must be the raw Go template body (crea_ha.* defines).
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
	if !strings.Contains(body, `define "crea_ha.message"`) {
		fail(fmt.Errorf("stdin is not a crea_ha template body"))
	}
	if !strings.Contains(body, `define "crea_ha.title"`) {
		fail(fmt.Errorf("stdin is missing crea_ha.title"))
	}
	tmpl, err := template.New("root").Funcs(funcs).Parse(body)
	if err != nil {
		fail(fmt.Errorf("parse template: %w", err))
	}

	cases := []struct {
		name      string
		data      data
		wantMsg   []string
		denyMsg   []string
		wantTitle []string
		denyTitle []string
	}{
		{
			name: "B=0 renders 0 not nd",
			data: data{Alerts: alerts{{
				Status:      "firing",
				Labels:      map[string]string{"alertname": "Key container frequent restarts", "host": "debian-server", "container": "qbittorrent"},
				Annotations: map[string]string{},
				Values:      map[string]float64{"B": 0},
			}}},
			wantMsg:   []string{"Сейчас: 0", "debian-server qbittorrent"},
			denyMsg:   []string{"н/д", "{{"},
			wantTitle: []string{"🔥 Key container frequent restarts"},
			denyTitle: []string{"н/д", "{{"},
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
			wantMsg:   []string{"Ошибка запроса метрик"},
			denyMsg:   []string{"humanizeDuration", "{{", "н/д", "Сейчас:"},
			wantTitle: []string{"🔥 Media USB metrics stale (> 10m)"},
		},
		{
			name: "resolved omits nd and includes where",
			data: data{Alerts: alerts{{
				Status:      "resolved",
				Labels:      map[string]string{"alertname": "Key container frequent restarts", "host": "debian-server", "container": "alloy"},
				Annotations: map[string]string{"value_display": "{{ humanizeDuration $values.B.Value }}"},
				Values:      map[string]float64{},
			}}},
			wantMsg:   []string{"debian-server alloy"},
			denyMsg:   []string{"н/д", "сейчас", "{{", "Сейчас:"},
			wantTitle: []string{"✅ Норма: Key container frequent restarts"},
			denyTitle: []string{"н/д", "сейчас", "{{", "Сейчас:"},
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
			wantMsg: []string{"Сейчас: 1 д 2 ч 3 мин"},
			denyMsg: []string{"н/д", "{{", "1d", "3m"},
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
			wantMsg: []string{"Нет данных от метрик"},
			denyMsg: []string{"н/д", "{{", "Сейчас:"},
		},
		{
			name: "cert unit spaced day",
			data: data{Alerts: alerts{{
				Status: "firing",
				Labels: map[string]string{"alertname": "movies.crearec.app TLS cert expiring", "host": "debian-server", "target": "movies.crearec.app"},
				Annotations: map[string]string{"value_unit": " д"},
				Values:      map[string]float64{"B": 12},
			}}},
			wantMsg: []string{"Сейчас: 12 д", "debian-server movies.crearec.app"},
			denyMsg: []string{"12d", "н/д"},
		},
		{
			name: "ha_message annotation preferred over value line",
			data: data{Alerts: alerts{{
				Status: "firing",
				Labels: map[string]string{"alertname": "Water data stale", "lastDataDate": "2026-03-20"},
				Annotations: map[string]string{
					"ha_message": "Вода: нет свежих данных WaterSmart с 2026-03-20",
				},
				Values: map[string]float64{"B": 1},
			}}},
			wantMsg:   []string{"Вода: нет свежих данных WaterSmart с 2026-03-20"},
			denyMsg:   []string{"Сейчас:", "{{", "н/д", "$labels"},
			wantTitle: []string{"🔥 Water data stale"},
		},
		{
			name: "unexpanded ha_message falls back to value line",
			data: data{Alerts: alerts{{
				Status: "firing",
				Labels: map[string]string{"alertname": "Water data stale"},
				Annotations: map[string]string{
					"ha_message": "Вода: нет свежих данных WaterSmart с {{ $labels.lastDataDate }}",
				},
				Values: map[string]float64{"B": 1},
			}}},
			wantMsg: []string{"Сейчас: 1"},
			denyMsg: []string{"{{", "$labels", "н/д"},
		},
	}

	for _, tc := range cases {
		var msgBuf bytes.Buffer
		if err := tmpl.ExecuteTemplate(&msgBuf, "crea_ha.message", tc.data); err != nil {
			fail(fmt.Errorf("%s: execute message: %w", tc.name, err))
		}
		msg := msgBuf.String()
		for _, w := range tc.wantMsg {
			if !strings.Contains(msg, w) {
				fail(fmt.Errorf("%s: missing %q in message:\n%s", tc.name, w, msg))
			}
		}
		for _, d := range tc.denyMsg {
			if strings.Contains(msg, d) {
				fail(fmt.Errorf("%s: forbidden %q in message:\n%s", tc.name, d, msg))
			}
		}

		var titleBuf bytes.Buffer
		if err := tmpl.ExecuteTemplate(&titleBuf, "crea_ha.title", tc.data); err != nil {
			fail(fmt.Errorf("%s: execute title: %w", tc.name, err))
		}
		title := titleBuf.String()
		for _, w := range tc.wantTitle {
			if !strings.Contains(title, w) {
				fail(fmt.Errorf("%s: missing %q in title:\n%s", tc.name, w, title))
			}
		}
		for _, d := range tc.denyTitle {
			if strings.Contains(title, d) {
				fail(fmt.Errorf("%s: forbidden %q in title:\n%s", tc.name, d, title))
			}
		}
		fmt.Printf("ok: %s\n", tc.name)
	}
}

func fail(err error) {
	fmt.Fprintf(os.Stderr, "test_ha_template: %v\n", err)
	os.Exit(1)
}
