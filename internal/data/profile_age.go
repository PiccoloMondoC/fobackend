// Package data provides persistence models, database operations, and data-integrity validation.
//
// focodebase/fobackend/internal/data/profile_age.go
package data

import (
	"time"

	"github.com/PiccoloMondoC/focodebase/fobackend/internal/signals"
)

// MeetsProfileAgePolicy evaluates the owner's private eligibility declaration.
func MeetsProfileAgePolicy(p UserProfile, at time.Time) bool {
	if p.DateOfBirth == nil {
		return false
	}
	birth, err := time.Parse("2006-01-02", *p.DateOfBirth)
	if err != nil || birth.Year() < 1 {
		return false
	}
	minimum, err := ProfileMinimumAge(p)
	return err == nil && signals.Age(birth, at) >= minimum
}

func ProfileMinimumAge(p UserProfile) (int, error) {
	if p.EligibilityCountry == nil {
		if p.EligibilityState != nil {
			return 0, signals.ErrJurisdiction
		}
		return 18, nil
	}
	if *p.EligibilityCountry != "US" {
		return 0, signals.ErrJurisdiction
	}
	state := ""
	if p.EligibilityState != nil {
		state = *p.EligibilityState
	}
	return signals.USMinimum(state)
}
