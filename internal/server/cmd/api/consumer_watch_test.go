// Package main provides API transport, routing, and HTTP boundary validation.
//
// focodebase/fobackend/internal/server/cmd/api/consumer_watch_test.go
package main

import (
	"net/http"
	"testing"
)

func TestRadarRecoveryOnlyAllowsListingAndWithdrawal(t *testing.T) {
	const list = "/api/v1/my-radar/watches"
	const item = list + "/c425910e-9189-4a11-a68a-68db2890eb0e"
	for _, tc := range []struct {
		method string
		path string
		want bool
	}{
		{http.MethodGet, list, true},
		{http.MethodDelete, item, true},
		{http.MethodPut, item, false},
		{http.MethodDelete, item + "/extra", false},
		{http.MethodDelete, list + "/invalid", false},
		{http.MethodGet, item, false},
	} {
		if got := radarRecoveryTransport(tc.method, tc.path); got != tc.want {
			t.Errorf("%s %s: got %t, want %t", tc.method, tc.path, got, tc.want)
		}
	}
}
