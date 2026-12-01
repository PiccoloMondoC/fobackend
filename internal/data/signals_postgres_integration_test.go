// Package data tests canonical Watch persistence and transaction integrity against PostgreSQL.
//
// focodebase/fobackend/internal/data/signals_postgres_integration_test.go

//go:build integration

package data

import (
	"context"
	"errors"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/PiccoloMondoC/focodebase/fobackend/internal/logging"
	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgxpool"
)

// TestSignalsWatchPostgreSQL initializes the canonical schema only in an explicitly
// designated disposable database. Schema objects remain; fixture rows roll back.
func TestSignalsWatchPostgreSQL(t *testing.T) {
	dsn := os.Getenv("CE_PROFILE_TEST_DATABASE_URL")
	if dsn == "" || os.Getenv("CE_PROFILE_TEST_DATABASE_DISPOSABLE") != "1" {
		t.Fatal("configure CE_PROFILE_TEST_DATABASE_URL and CE_PROFILE_TEST_DATABASE_DISPOSABLE=1")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		t.Fatal("invalid test database configuration")
	}
	cfg.MaxConns = 4
	cfg.ConnConfig.RuntimeParams["timezone"] = "UTC"
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal("cannot construct test database pool")
	}
	defer pool.Close()
	var db string
	if err := pool.QueryRow(ctx, "SELECT current_database()").Scan(&db); err != nil {
		t.Fatal("cannot connect to the configured test database")
	}
	if !strings.Contains(strings.ToLower(db), "test") {
		t.Fatal("a disposable database with test in its name is required")
	}

	logger, err := logging.InitLogging("signals-postgres-integration")
	if err != nil {
		t.Fatal("cannot initialize integration-test logging")
	}
	defer logger.Sync()
	if err := (&DBConnectionParamsModel{Logger: logger}).CreateTables(pool); err != nil {
		t.Fatalf("canonical schema initialization failed: %v", err)
	}

	tx, err := pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		cleanupCtx, cleanupCancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cleanupCancel()
		_ = tx.Rollback(cleanupCtx)
	}()
	exec := func(query string, args ...any) {
		t.Helper()
		if _, err := tx.Exec(ctx, query, args...); err != nil {
			t.Fatal(err)
		}
	}

	actor, merchant, offering, engagement, command := uuid.New(), uuid.New(), uuid.New(), uuid.New(), uuid.New()
	exec("INSERT INTO users(id,email) VALUES($1,$2)", actor, actor.String()+"@example.invalid")
	exec("INSERT INTO merchants(id,name) VALUES($1,$2)", merchant, "Signals test "+merchant.String())
	exec("INSERT INTO merchant_accounts(merchant_id,principal_user_id,account_status) VALUES($1,$2,'active')", merchant, actor)
	exec("INSERT INTO merchant_future_offerings(id,merchant_id,project_name,title,summary,access_policy) VALUES($1,$2,'Signals fixture','Public fixture','Test summary','invite_only')", offering, merchant)
	exec("INSERT INTO user_future_offering_engagements(id,user_id,future_offering_id,watch_state) VALUES($1,$2,$3,NULL)", engagement, actor, offering)

	// A NULL Watch state represents no explicit Watch selection.
	assertUnselected := func() {
		t.Helper()
		var unselected bool
		if err := tx.QueryRow(ctx, "SELECT watch_state IS NULL FROM user_future_offering_engagements WHERE id=$1", engagement).Scan(&unselected); err != nil || !unselected {
			t.Fatalf("expected no explicit Watch selection: %v", err)
		}
	}
	assertUnselected()

	// Each expected constraint failure is isolated by a PostgreSQL savepoint.
	reject := func(sub pgx.Tx, want, query string, args ...any) {
		t.Helper()
		_, err := sub.Exec(ctx, query, args...)
		var pgErr *pgconn.PgError
		if !errors.As(err, &pgErr) || pgErr.Code != want {
			t.Fatalf("expected SQLSTATE %s, got %v", want, err)
		}
		if err := sub.Rollback(ctx); err != nil {
			t.Fatal(err)
		}
	}
	for _, invalid := range []string{"background", "invalid"} {
		sub, err := tx.Begin(ctx)
		if err != nil {
			t.Fatal(err)
		}
		reject(sub, "23514", "UPDATE user_future_offering_engagements SET watch_state=$2 WHERE id=$1", engagement, invalid)
	}

	// Explicit Watch can be stored and then withdrawn without deleting the row.
	exec("UPDATE user_future_offering_engagements SET watch_state='explicit' WHERE id=$1", engagement)
	var state string
	if err := tx.QueryRow(ctx, "SELECT watch_state FROM user_future_offering_engagements WHERE id=$1", engagement).Scan(&state); err != nil || state != "explicit" {
		t.Fatalf("explicit Watch was not stored: %v", err)
	}
	exec("UPDATE user_future_offering_engagements SET watch_state=NULL WHERE id=$1", engagement)
	assertUnselected()

	const insertCommand = "INSERT INTO signal_watch_commands(user_id,future_offering_id,command_id,selected,changed) VALUES($1,$2,$3,true,true)"
	exec(insertCommand, actor, offering, command)
	var selected, changed bool
	var sequence int64
	var occurredAt time.Time
	if err := tx.QueryRow(ctx, "SELECT selected,changed,sequence,occurred_at FROM signal_watch_commands WHERE user_id=$1 AND future_offering_id=$2 AND command_id=$3", actor, offering, command).Scan(&selected, &changed, &sequence, &occurredAt); err != nil || !selected || !changed || sequence <= 0 || occurredAt.IsZero() {
		t.Fatalf("Watch command fields or database-generated metadata are invalid: %v", err)
	}
	sub, err := tx.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := sub.Exec(ctx, "UPDATE user_future_offering_engagements SET watch_state='explicit' WHERE id=$1", engagement); err != nil {
		t.Fatal(err)
	}
	reject(sub, "23505", insertCommand, actor, offering, command)
	assertUnselected()
	var count int
	if err := tx.QueryRow(ctx, "SELECT count(*) FROM signal_watch_commands WHERE user_id=$1 AND future_offering_id=$2 AND command_id=$3", actor, offering, command).Scan(&count); err != nil || count != 1 {
		t.Fatalf("duplicate command must not create another journal row: count=%d err=%v", count, err)
	}
	if err := tx.Rollback(ctx); err != nil {
		t.Fatal(err)
	}
	var remaining int
	if err := pool.QueryRow(ctx, `SELECT
		(SELECT count(*) FROM users WHERE id=$1) +
		(SELECT count(*) FROM merchants WHERE id=$2) +
		(SELECT count(*) FROM merchant_accounts WHERE merchant_id=$2) +
		(SELECT count(*) FROM merchant_future_offerings WHERE id=$3) +
		(SELECT count(*) FROM user_future_offering_engagements WHERE id=$4) +
		(SELECT count(*) FROM signal_watch_commands WHERE command_id=$5)`, actor, merchant, offering, engagement, command).Scan(&remaining); err != nil || remaining != 0 {
		t.Fatalf("all fixture rows must roll back: count=%d err=%v", remaining, err)
	}
}
