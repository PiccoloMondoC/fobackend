// Package data provides account identity completion and administrative identity safeguards.
// focodebase/fobackend/internal/data/admin_identity.go

package data

import (
	"context"
	"errors"
	"strings"
	"time"

	"github.com/google/uuid"
)

// AdministrativeIdentity exposes display information without private profile values.
type AdministrativeIdentity struct {
	UserID          uuid.UUID `json:"user_id"`
	UserHandle      *string   `json:"user_handle"`
	EmailPrefix     string    `json:"email_prefix"`
	ProfileComplete bool      `json:"profile_complete"`
	AgeEligible     bool      `json:"-"`
}

func administrativeIdentity(id uuid.UUID, email string, p *UserProfile, privateNamePresent, claimed bool) (*AdministrativeIdentity, error) {
	at := strings.LastIndexByte(email, '@')
	if id == uuid.Nil || at <= 0 || at == len(email)-1 || strings.Contains(email[:at], "@") || strings.TrimSpace(email[:at]) == "" || !profileClean(email[:at], false) {
		return nil, errors.New("invalid administrative identity")
	}
	identity := &AdministrativeIdentity{UserID: id, EmailPrefix: email[:at]}
	if p == nil || p.DeletedAt != nil || !privateNamePresent || !claimed {
		return identity, nil
	}
	if p.UserHandle == nil || strings.TrimSpace(*p.UserHandle) == "" || ProfileFieldProblem("user_handle", p.UserHandle) != "" {
		return identity, nil
	}
	identity.ProfileComplete = true
	handle := *p.UserHandle
	identity.UserHandle = &handle
	return identity, nil
}

// ReadAdministrativeIdentities uses a bounded, nonlocking statement.
// Callers authorize first and close earlier cursors before invoking it.
func ReadAdministrativeIdentities(ctx context.Context, q profileQueryer, ids ...uuid.UUID) (map[uuid.UUID]*AdministrativeIdentity, error) {
	unique := SortedGovernanceLockOrder(ids...)
	result := make(map[uuid.UUID]*AdministrativeIdentity, len(unique))
	if len(unique) == 0 {
		return result, nil
	}
	if len(unique) > 2000 {
		return nil, errors.New("administrative identity read exceeds bound")
	}
	rows, err := q.Query(ctx, `
		SELECT u.id, u.email::text, p.user_handle::text, p.deleted_at,
		       pi.full_legal_name, to_char(pi.date_of_birth,'YYYY-MM-DD'),
		       pi.eligibility_country, pi.eligibility_state,
		       EXISTS(SELECT 1 FROM global_handles gh
		              WHERE gh.entity_type='user' AND gh.entity_id=u.id AND gh.handle=p.user_handle)
		FROM users u
		LEFT JOIN user_profiles p ON p.user_id=u.id
		LEFT JOIN user_profile_private_identities pi ON pi.user_id=u.id
		WHERE u.id=ANY($1::uuid[])
	`, unique)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	now := time.Now().UTC()
	for rows.Next() {
		var id uuid.UUID
		var email string
		var p UserProfile
		var privateName *string
		var claimed bool
		if err = rows.Scan(&id, &email, &p.UserHandle, &p.DeletedAt, &privateName, &p.DateOfBirth, &p.EligibilityCountry, &p.EligibilityState, &claimed); err != nil {
			return nil, err
		}
		namePresent := privateName != nil && strings.TrimSpace(*privateName) != "" && ProfileFieldProblem("full_legal_name", privateName) == ""
		birthDatePresent := p.DateOfBirth != nil && ProfileFieldProblem("date_of_birth", p.DateOfBirth) == ""
		identity, err := administrativeIdentity(id, email, &p, namePresent && birthDatePresent, claimed)
		if err != nil {
			return nil, err
		}
		identity.AgeEligible = identity.ProfileComplete && MeetsProfileAgePolicy(p, now)
		result[id] = identity
	}
	if err = rows.Err(); err != nil {
		return nil, err
	}
	if len(result) != len(unique) {
		return nil, errors.New("administrative identity reference unavailable")
	}
	return result, nil
}