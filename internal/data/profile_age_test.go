// Package data provides persistence models, database operations, and data-integrity validation.
//
// focodebase/fobackend/internal/data/profile_age_test.go
package data

import (
	"testing"
	"time"
)

func TestProfileAgePolicy(t *testing.T) {
	at := time.Date(2026, time.November, 5, 0, 0, 0, 0, time.UTC)
	us, al, ne, ms, tx, invalid := "US", "AL", "NE", "MS", "TX", "XX"
	for _, tt := range []struct {
		name, birth    string
		country, state *string
		want           bool
	}{
		{"blank jurisdiction at 18", "2008-11-05", nil, nil, true},
		{"day before 18", "2008-11-06", nil, nil, false},
		{"blank US state", "2008-11-05", &us, nil, true},
		{"Texas at 18", "2008-11-05", &us, &tx, true},
		{"Alabama at 18", "2008-11-05", &us, &al, false},
		{"Nebraska at 19", "2007-11-05", &us, &ne, true},
		{"Mississippi at 20", "2006-11-05", &us, &ms, false},
		{"Mississippi at 21", "2005-11-05", &us, &ms, true},
		{"invalid state", "1990-11-05", &us, &invalid, false},
		{"state without country", "1990-11-05", nil, &al, false},
	} {
		t.Run(tt.name, func(t *testing.T) {
			p := UserProfile{DateOfBirth: &tt.birth, EligibilityCountry: tt.country, EligibilityState: tt.state}
			if got := MeetsProfileAgePolicy(p, at); got != tt.want {
				t.Fatalf("eligibility = %t, want %t", got, tt.want)
			}
		})
	}
	if MeetsProfileAgePolicy(UserProfile{}, at) {
		t.Fatal("missing birth date passed eligibility")
	}
}
