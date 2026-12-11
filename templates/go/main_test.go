package main

import (
	"strconv"
	"testing"
)

func TestParsePort(t *testing.T) {
	cases := []struct {
		name    string
		raw     string
		want    string
		wantErr bool
	}{
		{name: "empty defaults to 3000", raw: "", want: "3000"},
		{name: "min port", raw: "1", want: "1"},
		{name: "max port", raw: "65535", want: "65535"},
		{name: "leading zero normalized", raw: "08080", want: "8080"},
		{name: "zero rejected", raw: "0", wantErr: true},
		{name: "negative rejected", raw: "-1", wantErr: true},
		{name: "above 65535 rejected", raw: "65536", wantErr: true},
		{name: "non-numeric rejected", raw: "abc", wantErr: true},
		{name: "whitespace rejected", raw: " 80 ", wantErr: true},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := parsePort(tc.raw)
			if tc.wantErr {
				if err == nil {
					t.Fatalf("parsePort(%q) expected error, got %q", tc.raw, got)
				}
				return
			}
			if err != nil {
				t.Fatalf("parsePort(%q) unexpected error: %v", tc.raw, err)
			}
			if got != tc.want {
				t.Fatalf("parsePort(%q) = %q, want %q", tc.raw, got, tc.want)
			}
		})
	}
}

func FuzzParsePort(f *testing.F) {
	for _, seed := range []string{"", "3000", "1", "65535", "0", "-1", "65536", "abc", " 80 "} {
		f.Add(seed)
	}
	f.Fuzz(func(t *testing.T, raw string) {
		got, err := parsePort(raw)
		if err != nil {
			return
		}
		n, convErr := strconv.Atoi(got)
		if convErr != nil || n < 1 || n > 65535 {
			t.Fatalf("parsePort(%q) returned invalid port %q (err=%v)", raw, got, convErr)
		}
	})
}
