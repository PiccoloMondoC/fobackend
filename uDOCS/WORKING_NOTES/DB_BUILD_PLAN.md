# Sagrenti Identity Database Rebuild Plan

Status: schema comparison completed; transfer preparation in progress. This plan
does not authorize deleting a volume or switching the application database.

## Evidence

- The owner created a full application database backup.
- The owner restored it successfully into `sagrenti_restore_check_01` using
  `pg_restore --single-transaction --exit-on-error`; exit status was zero.
- The supplied schema export is PostgreSQL 17.5.
- The supplied current `database.go` remains the sole canonical schema source.
- The isolated Watch integration test passed against a freshly initialized database.

## Confirmed differences relevant to recovery

| Area | Saved application schema | Current canonical schema |
| --- | --- | --- |
| Table names | 102, including audit partitions | Matching 102 table names |
| Private identity | Legal name and timestamps | Adds nullable `date_of_birth`, `eligibility_country`, `eligibility_state` |
| Watch state | Required; accepts `explicit` and `background` | Nullable; accepts only `explicit` or NULL |

The initial column-name comparison identified the three private identity additions.
Matching table and column names alone do not establish complete restore
compatibility: constraints, dependencies, triggers, ownership, and actual stored
values also govern the transfer.

Existing users must supply their own missing birth dates after recovery. No date,
jurisdiction, age qualification, Watch choice, or consumer action will be invented.

## Recovery approach

1. **Retain the current volume and verified backup.** Create a separately named
   replacement volume. Keep the current PostgreSQL service and application
   connection in place during the rehearsal. Pin the rehearsal database to the
   currently running PostgreSQL image, rather than pulling a newer floating tag.

2. **Inspect transfer prerequisites.** Obtain aggregate Watch-state counts from the
   restored copy and identify the application database role. Review role grants,
   PostgreSQL extensions, data formats, keys, and constraints needed by the target.
   Passwords, account records, and backup row data remain on the owner's machine.

3. **Produce the target schema through `database.go`.** Use the existing canonical
   initializer against an isolated database in the new volume. No second schema
   definition, startup ALTER TABLE migration, or runtime compatibility path will
   be introduced. Do not run application bootstrap or seeding against the data
   transfer target before reviewing collisions with retained reference records.

4. **Rehearse data transfer.** Preserve existing IDs, legal names, handles,
   merchants, offerings, media references, security records, governance history,
   audit partitions, and engagement histories. A full old-schema restore is only
   a backup-verification step; it is not the new application schema. Review
   explicit source/target columns and restore ordering. A phased restore using
   canonical schema metadata will be evaluated so that keys and constraints can
   be installed and validated without silently bypassing application safeguards.

5. **Resolve any incompatible stored values before transfer.** The current schema
   will reject `background` Watch values. If any exist, report their aggregate
   counts and propose their disposition for owner agreement. Do not silently
   convert them to explicit Watch, discard rows, fabricate events, or add a legacy
   support path. Preserve the untouched source and backup throughout.

6. **Validate the candidate.** Compare exact table counts, IDs, key relationships,
   timestamp ranges, audit partitions, and applicable sequence state. Validate
   constraints and required triggers. Check application-role access, session and
   token behavior, private identity loading, legal-name/handle preservation,
   merchant access, existing offering/media access, and explicit Watch counts.
   Test identity completion with a retained account that lacks a birth date.

7. **Prepare a controlled cutover.** Stop application writes, take and verify a
   fresh final backup, and repeat the validated transfer using that snapshot.
   The earlier backup is a recovery checkpoint, not a guarantee that later
   application changes have been captured. Present exact Compose changes,
   startup commands, acceptance checks, and rollback commands before switching.

8. **Retain rollback capability.** Keep the original volume and matching source
   and configuration. If writes occur on the new database after cutover, switching
   back requires explicit handling of those writes; a volume switch alone cannot
   preserve them. Volume deletion is a separate later decision.

## Application corrections tracked separately

The account menu must not use “Complete your identity” as a person's identity.
Identity-loading errors must be distinguished from confirmed incomplete identity,
with a usable retry experience that preserves age and authorization requirements.
Repairing the database does not by itself correct those presentation behaviors.

## Next read-only checks

From the Compose directory:

```bash
docker compose exec -T postgres psql -X -U postgres \
  -d sagrenti_restore_check_01 \
  -c "SELECT watch_state, engagement_status, count(*) AS rows
      FROM public.user_future_offering_engagements
      GROUP BY watch_state, engagement_status
      ORDER BY watch_state, engagement_status;"

docker compose exec -T go-backend printenv POSTGRES_USER
```

These return aggregate counts and a database role name, not consumer records or
credentials. Their results determine the next concrete transfer commands.
