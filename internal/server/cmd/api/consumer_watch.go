// Package main provides API transport, routing, and HTTP boundary validation.
//
// focodebase/fobackend/internal/server/cmd/api/consumer_watch.go
package main

import (
	"errors"
	"net/http"
	"strings"
	"time"

	"github.com/PiccoloMondoC/focodebase/fobackend/internal/data"
	"github.com/PiccoloMondoC/focodebase/fobackend/internal/services"
	"github.com/PiccoloMondoC/focodebase/fobackend/internal/signals"
	"github.com/google/uuid"
)

// Radar recovery bypasses profile/age admission only. Authentication and
// maintenance checks still apply. PUT never takes this path.
func radarRecoveryTransport(method, path string) bool {
	const prefix = "/api/v1/my-radar/watches"
	if method == http.MethodGet {
		return path == prefix
	}
	if method != http.MethodDelete || !strings.HasPrefix(path, prefix+"/") {
		return false
	}
	id, err := uuid.Parse(strings.TrimPrefix(path, prefix+"/"))
	return err == nil && id != uuid.Nil
}

func (app *Application) SetConsumerWatchHandler(w http.ResponseWriter, r *http.Request) {
	actor, ok := app.profileActor(w, r)
	if !ok {
		return
	}
	offering, ok := app.parseFutureOfferingIDParam(w, r)
	if !ok {
		return
	}
	keys := r.Header.Values("Idempotency-Key")
	if len(keys) != 1 {
		app.respondWithErrorCode(w, 400, "invalid_command_key", "Supply one Watch command key.")
		return
	}
	key, err := uuid.Parse(keys[0])
	if err != nil || key == uuid.Nil {
		app.respondWithErrorCode(w, 400, "invalid_command_key", "Supply a valid Watch command key.")
		return
	}
	err = app.InternalServices.SetConsumerWatch(r.Context(), actor, offering, key, r.Method == http.MethodPut)
	switch {
	case err == nil:
		w.WriteHeader(http.StatusNoContent)
	case errors.Is(err, services.ErrWatchCommandConflict):
		app.respondWithErrorCode(w, 409, "command_conflict", "This Watch command key was already used.")
	case errors.Is(err, signals.ErrQualification), errors.Is(err, signals.ErrJurisdiction), errors.Is(err, data.ErrProfileAccount):
		app.respondWithErrorCode(w, 403, "watch_ineligible", "Your account is not eligible to watch this offering.")
	default:
		app.offeringFailure(w, r, err)
	}
}

func (app *Application) ListConsumerWatchesHandler(w http.ResponseWriter, r *http.Request) {
	actor, ok := app.profileActor(w, r)
	if !ok {
		return
	}
	values := r.URL.Query()
	dateValue, idValue := values.Get("before"), values.Get("before_id")
	var before *time.Time
	var beforeID uuid.UUID
	if dateValue != "" || idValue != "" {
		date, dateErr := time.Parse(time.RFC3339Nano, dateValue)
		id, idErr := uuid.Parse(idValue)
		if dateErr != nil || idErr != nil || id == uuid.Nil {
			app.respondWithErrorCode(w, 400, "invalid_cursor", "The myRadar page cursor is invalid.")
			return
		}
		before, beforeID = &date, id
	}
	items, next, err := app.InternalServices.ConsumerWatches(r.Context(), actor, before, beforeID)
	if err != nil {
		app.offeringFailure(w, r, err)
		return
	}
	result := map[string]any{"items": items}
	if next != nil {
		result["next_before"] = next
		result["next_before_id"] = items[len(items)-1].ID
	}
	app.respondWithJSON(w, 200, jsonResponse{Data: result})
}
