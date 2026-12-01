// Package services coordinates application workflows, authorization, and transactional domain operations.
//
// focodebase/fobackend/internal/services/consumer_watch.go
package services

import (
	"context"
	"errors"
	"time"

	"github.com/PiccoloMondoC/focodebase/fobackend/internal/data"
	"github.com/PiccoloMondoC/focodebase/fobackend/internal/signals"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
)

var ErrWatchCommandConflict = errors.New("watch command key already used")

type RadarWatch struct {
	ID uuid.UUID `json:"id"`
	Title string `json:"title"`
	Public bool `json:"public"`
}

// SetConsumerWatch applies an explicit selection. An authenticated owner can
// withdraw even after the offering closes or their eligibility changes.
func (s *Service) SetConsumerWatch(ctx context.Context, actor, offering, key uuid.UUID, watch bool) error {
	ctx, cancel, err := s.profileRequest(ctx, actor)
	if err != nil {
		return err
	}
	defer cancel()

	return s.profileTransaction(ctx, func(tx pgx.Tx) error {
		profiles := &s.Models.UserProfile
		if err := profiles.LockProfileAccountTx(ctx, tx, actor); err != nil {
			return err
		}

		var previous bool
		err := tx.QueryRow(ctx, "SELECT selected FROM signal_watch_commands WHERE user_id=$1 AND future_offering_id=$2 AND command_id=$3", actor, offering, key).Scan(&previous)
		if err == nil {
			if previous != watch {
				return ErrWatchCommandConflict
			}
			return nil
		}
		if !errors.Is(err, pgx.ErrNoRows) {
			return err
		}

		var locked uuid.UUID
		err = tx.QueryRow(ctx, "SELECT id FROM merchant_future_offerings WHERE id=$1 FOR UPDATE", offering).Scan(&locked)
		if errors.Is(err, pgx.ErrNoRows) {
			return data.ErrMerchantFutureOfferingNotFound
		}
		if err != nil {
			return err
		}
		if watch {
			if _, _, err := s.Models.MerchantFutureOffering.PublicOfferingTx(ctx, tx, offering); err != nil {
				return err
			}
			identities, err := data.ReadAdministrativeIdentities(ctx, tx, actor)
			if err != nil {
				return err
			}
			identity := identities[actor]
			if identity == nil || !identity.ProfileComplete || !identity.AgeEligible {
				return signals.ErrQualification
			}
			profile := &data.UserProfile{UserID: actor}
			if err := profiles.LoadPrivateProfileIdentityTx(ctx, tx, profile); err != nil {
				return err
			}
			if profile.DateOfBirth == nil {
				return signals.ErrQualification
			}
			birth, err := time.Parse(time.DateOnly, *profile.DateOfBirth)
			if err != nil {
				return signals.ErrQualification
			}
			minimum, err := data.ProfileMinimumAge(*profile)
			if err != nil {
				return err
			}
			// Authentication and the locked active-account row establish
			// admission under the existing account activation contract.
			evidence := signals.Evidence{
				Authenticated: true, VerifiedEmail: true, IdentityComplete: true, Authentic: true,
				BirthDate: birth, JurisdictionResolved: true, JurisdictionMinimum: minimum,
			}
			if err := signals.Qualify(evidence, signals.OfferingRules{Active: true}, signals.Watch, time.Now().UTC()); err != nil {
				return err
			}
		}

		var changed bool
		if watch {
			result, err := tx.Exec(ctx, `
				INSERT INTO user_future_offering_engagements (user_id,future_offering_id,watch_state)
				VALUES ($1,$2,'explicit')
				ON CONFLICT (user_id,future_offering_id) WHERE deleted_at IS NULL
				DO UPDATE SET watch_state='explicit', last_activity_at=clock_timestamp(),
				 engagement_status=CASE WHEN user_future_offering_engagements.engagement_status='removed'
				                        THEN 'active' ELSE user_future_offering_engagements.engagement_status END
				WHERE user_future_offering_engagements.watch_state IS DISTINCT FROM 'explicit'
				   OR user_future_offering_engagements.engagement_status='removed'
			`, actor, offering)
			if err != nil {
				return err
			}
			changed = result.RowsAffected() != 0
		} else {
			result, err := tx.Exec(ctx, `
				UPDATE user_future_offering_engagements SET watch_state=NULL,last_activity_at=clock_timestamp()
				WHERE user_id=$1 AND future_offering_id=$2 AND deleted_at IS NULL AND watch_state='explicit'
			`, actor, offering)
			if err != nil {
				return err
			}
			changed = result.RowsAffected() != 0
		}

		_, err = tx.Exec(ctx, `
			INSERT INTO signal_watch_commands (user_id,future_offering_id,command_id,selected,changed)
			VALUES ($1,$2,$3,$4,$5)
		`, actor, offering, key, watch, changed)
		return err
	})
}

// ConsumerWatches reads only the authenticated account's own selections.
func (s *Service) ConsumerWatches(ctx context.Context, actor uuid.UUID, before *time.Time, beforeID uuid.UUID) ([]RadarWatch, *time.Time, error) {
	ctx, cancel, err := s.profileRequest(ctx, actor)
	if err != nil {
		return nil, nil, err
	}
	defer cancel()
	rows, err := s.Models.DB.Query(ctx, `
		SELECT f.id, COALESCE(f.title,'Future Offering'), e.last_activity_at,
		       f.status='published' AND f.deleted_at IS NULL AND p.future_offering_id IS NOT NULL
		       AND p.closed_at IS NULL AND EXISTS (
		        SELECT 1 FROM merchant_accounts a JOIN users u ON u.id=a.principal_user_id
		        JOIN merchants m ON m.id=a.merchant_id
		        WHERE a.merchant_id=f.merchant_id AND a.account_status='active'
		          AND a.deleted_at IS NULL AND u.is_active AND u.deleted_at IS NULL AND m.deleted_at IS NULL
		       )
		FROM user_future_offering_engagements e
		JOIN merchant_future_offerings f ON f.id=e.future_offering_id
		LEFT JOIN future_offering_publication p ON p.future_offering_id=f.id
		WHERE e.user_id=$1 AND e.watch_state='explicit' AND e.deleted_at IS NULL
		  AND e.engagement_status IN ('active','muted')
		  AND ($2::timestamptz IS NULL OR (e.last_activity_at,f.id)<($2,$3))
		ORDER BY e.last_activity_at DESC,f.id DESC LIMIT 51
	`, actor, before, beforeID)
	if err != nil {
		return nil, nil, err
	}
	defer rows.Close()
	items := make([]RadarWatch, 0, 50)
	var last time.Time
	for rows.Next() {
		if len(items) == 50 {
			return items, &last, nil
		}
		var item RadarWatch
		if err := rows.Scan(&item.ID, &item.Title, &last, &item.Public); err != nil {
			return nil, nil, err
		}
		if !item.Public {
			item.Title = "Future Offering"
		}
		items = append(items, item)
	}
	return items, nil, rows.Err()
}

// loadPublicWatchCounts adds display counts for already authorized public rows.
func loadPublicWatchCounts(ctx context.Context, tx pgx.Tx, items []FutureOfferingPreview) error {
	if len(items) == 0 {
		return nil
	}
	indexes := make(map[uuid.UUID]int, len(items))
	ids := make([]uuid.UUID, 0, len(items))
	for i, item := range items {
		ids = append(ids, item.Offering.ID)
		indexes[item.Offering.ID] = i
	}
	rows, err := tx.Query(ctx, `
		SELECT e.future_offering_id, count(*)
		FROM user_future_offering_engagements e JOIN users u ON u.id=e.user_id
		WHERE e.future_offering_id=ANY($1::uuid[]) AND e.watch_state='explicit'
		  AND e.deleted_at IS NULL AND e.engagement_status IN ('active','muted')
		  AND u.is_active AND u.deleted_at IS NULL
		GROUP BY e.future_offering_id
	`, ids)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var id uuid.UUID
		var count int64
		if err := rows.Scan(&id, &count); err != nil {
			return err
		}
		items[indexes[id]].WatchCount = count
	}
	return rows.Err()
}
