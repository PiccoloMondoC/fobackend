// Package main provides account identity completion and administrative identity safeguards.
// focodebase/fobackend/internal/server/cmd/api/routes.go

// GTM:
//
//	Layer: 2.1 API / Routing Foundation
//	Release Class: SPINE
//	Reason:
//	  Canonical HTTP route registration is release-critical platform
//	  infrastructure. This file defines the public, authenticated, privileged,
//	  administrative, health, observability, and development-only entry points
//	  for the Platform API. It establishes the middleware boundaries,
//	  authentication requirements, permission enforcement, public-route
//	  registry, route ordering, and versioned API surface required by every
//	  release-critical domain.
//
// SPINE Rule:
//
//	Keep compiling.
//	Keep production-ready.
//	Preserve canonical route ownership.
//	Preserve public versus authenticated route separation.
//	Preserve authentication and permission enforcement.
//	Preserve static routes before conflicting parameterized routes.
//	Preserve development-only middleware and diagnostics boundaries.
//	Preserve public-route registry synchronization.
//	Preserve health, readiness, and metrics endpoints.
//	Preserve JSON not-found behavior.
//	Do not register DEFERRED domains.
//	Do not retain duplicate, conflicting, stale, or commented-out routes.
//	Do not introduce generic route namespaces without a canonical domain owner.
//	Do not weaken middleware, actor, role, or permission boundaries.
//	Do not block release-critical SPINE domains through unrelated deferred work.
//
// Routing Convention:
//
//	Use permission string literals in RequirePermission(...) route
//	registration throughout this file for consistency. Do not introduce
//	isolated permission constants unless this file is intentionally
//	migrated to a different convention as a whole.
package main

import (
	"net/http"
	"strings"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/go-chi/cors"
	"github.com/prometheus/client_golang/prometheus/promhttp"
)

func isDevelopmentEnvironment(env string) bool {
	env = strings.ToLower(strings.TrimSpace(env))
	return env == "dev" || env == "development"
}

func (app *Application) Routes() http.Handler {
	r := chi.NewRouter()

	// Global middleware (applies to all routes)
	r.Use(middleware.RequestID)
	r.Use(middleware.RealIP)
	r.Use(middleware.Logger)
	r.Use(middleware.Recoverer)

	// FRONTEND_URL is the canonical browser origin for both emailed browser
	// links and credentialed CORS. Bootstrap validates it before the API starts,
	// so routing never carries an independent development/production origin.
	allowedOrigins := []string{app.Config.Bootstrap.FrontendURL}

	r.Use(cors.Handler(cors.Options{
		AllowedOrigins: allowedOrigins,
		AllowedMethods: []string{"GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"},
		AllowedHeaders: []string{
			"Accept",
			"Authorization",
			"Content-Type",
			"X-CSRF-Token",
			"X-Merchant-ID",
			"Idempotency-Key",
			// Administrative profile operations name their target account
			// with this header; without it browsers could not reach them.
			"X-Target-User-ID",
		},
		ExposedHeaders:   []string{"Link"},
		AllowCredentials: true,
		MaxAge:           300,
	}))

	// ---- Public routes (no auth) ----
	r.Get("/", app.RootHandler)
	app.registerPublic("GET", "/")

	r.Get("/healthz", app.LivenessHandler)
	app.registerPublic("GET", "/healthz")

	r.Get("/readyz", app.ReadinessHandler)
	app.registerPublic("GET", "/readyz")

	// Prometheus (public by design; protect via network policy if needed)
	r.Handle("/metrics", promhttp.Handler())
	app.registerPublic("GET", "/metrics")

	// Development-only (don't advertise)
	if isDevelopmentEnvironment(app.Config.Bootstrap.Env) {
		r.Get("/debug/context", app.DebugContextHandler)
	}

	// API v1 routes
	r.Route("/api/v1", func(v1 chi.Router) {
		// Inject trusted IDs into context for all v1 endpoints
		v1.Use(app.InjectApplicationContextMiddleware)
        v1.Use(app.identityMaintenanceGate)

		// Development-only fallback context.
		// Never install synthetic trusted identifiers in production.
		if isDevelopmentEnvironment(app.Config.Bootstrap.Env) {
			v1.Use(app.DevFallbackContextMiddleware)
		}

        v1.Get("/site-maintenance/status", app.PublicMaintenanceHandler)
        app.registerPublic("GET", "/api/v1/site-maintenance/status")
        // Auth establishes the actor; the service revalidates Root standing and
        // permissions live under lock, including auditing denied attempts.
        v1.With(app.AuthMiddleware, app.RateLimitMiddleware).Get("/site-maintenance", app.MaintenanceWorkspaceHandler)
        v1.With(app.AuthMiddleware, app.RateLimitMiddleware).Put("/site-maintenance/announcement", app.maintenanceCommandHandler("save"))
        v1.With(app.AuthMiddleware, app.RateLimitMiddleware).Post("/site-maintenance/announcement/cancel", app.maintenanceCommandHandler("cancel"))
        v1.With(app.AuthMiddleware, app.RateLimitMiddleware).Post("/site-maintenance/activate", app.maintenanceCommandHandler("activate"))
        v1.With(app.AuthMiddleware, app.RateLimitMiddleware).Post("/site-maintenance/restore", app.maintenanceCommandHandler("restore"))

		// ---- PUBLIC API ROUTES (no auth required) ----

		// ---- PUBLIC IDENTITY AND AUTHENTICATION ROUTES ----
        v1.With(app.RateLimitMiddleware).Post("/installation/root-bootstrap/complete", app.CompleteRootBootstrapHandler)
        app.registerPublic("POST", "/api/v1/installation/root-bootstrap/complete")

		// User Activation Routes.
		//
		// Activation-token redemption is public bearer-credential exchange. The
		// plaintext bearer credential is the proof; an inactive account cannot yet
		// authenticate.
		v1.With(app.RateLimitMiddleware).
			Post("/user/activate", app.ActivateUserHandler)
		app.registerPublic(
			"POST",
			"/api/v1/user/activate",
		)

		// Activation-link resend is public, rate-limited, and deliberately
		// non-enumerating because inactive accounts cannot authenticate.
		v1.With(app.RateLimitMiddleware).
			Post(
				"/user/activation/resend",
				app.ResendActivationLinkHandler,
			)
		app.registerPublic(
			"POST",
			"/api/v1/user/activation/resend",
		)

		// Manual email confirmation by six-digit code. Public, rate-limited,
		// and non-enumerating; per-code and per-account failure limits are
		// enforced authoritatively in the service/data layers.
		v1.With(app.RateLimitMiddleware).
			Post(
				"/user/activation/confirm-code",
				app.ConfirmEmailCodeHandler,
			)
		app.registerPublic(
			"POST",
			"/api/v1/user/activation/confirm-code",
		)

		v1.With(app.AuthMiddleware).
			Get(
				"/user/activation/status",
				app.GetUserActivationStatusHandler,
			)

		// Public signup and authentication.
		v1.With(app.RateLimitMiddleware).
			Post("/user/signup", app.SignupUserHandler)
		app.registerPublic(
			"POST",
			"/api/v1/user/signup",
		)

		v1.With(app.RateLimitMiddleware).
			Post("/user/login", app.LoginHandler)
		app.registerPublic(
			"POST",
			"/api/v1/user/login",
		)

		v1.With(app.RateLimitMiddleware).
			Post("/user/token/refresh", app.RefreshTokenHandler)
		app.registerPublic(
			"POST",
			"/api/v1/user/token/refresh",
		)

		// Password recovery is public, rate-limited, and non-enumerating. The
		// reset credential itself is the bearer proof for redemption.
		// Static /user/password/* routes are registered before any future
		// parameterized sibling.
		v1.With(app.RateLimitMiddleware).
			Post("/user/password/forgot", app.RequestPasswordResetHandler)
		app.registerPublic(
			"POST",
			"/api/v1/user/password/forgot",
		)

		v1.With(app.RateLimitMiddleware).
			Post("/user/password/reset", app.ResetPasswordHandler)
		app.registerPublic(
			"POST",
			"/api/v1/user/password/reset",
		)

		// Authenticated password change verifies the current password, so it
		// is rate-limited before authentication to bound guessing with a
		// captured access token.
		v1.With(app.RateLimitMiddleware, app.AuthMiddleware).
			Post("/user/password/change", app.ChangePasswordHandler)

		// Authenticated self-service initial password establishment for an
		// active account that has no password yet.
		v1.With(app.AuthMiddleware).
			Post("/user/password", app.SetPasswordHandler)

		// Logout revokes the authenticated caller's own session.
		v1.With(app.AuthMiddleware).
			Post("/user/logout", app.LogoutHandler)

		// ---- AUTHENTICATED AND PRIVILEGED API ROUTES ----

		// Role & Permission Routes
		//
		// Route permission names are identical to the names handlers re-check
		// and to the seeded permission catalog. Administrative roles
		// (super_admin, admin) are never assigned or revoked here; they are
		// governed exclusively through /admin-governance.
		v1.Route("/roles", func(rr chi.Router) {
			rr.Use(app.AuthMiddleware, app.RequireInternalRole)
			rr.With(app.RequirePermission("list_roles")).Get("/", app.ListRolesHandler)
			rr.With(app.RequirePermission("create_role")).Post("/", app.CreateRoleHandler)
			rr.With(app.RequirePermission("assign_role")).Post("/assign", app.AssignRoleToUserHandler)
			rr.With(app.RequirePermission("revoke_role")).Post("/revoke", app.RevokeRoleFromUserHandler)
			rr.With(app.RequirePermission("read_user_roles")).Get("/user/{userID}", app.GetRolesForUserHandler)
			rr.With(app.RequirePermission("read_role")).Get("/{roleID}", app.GetRoleByIDHandler)
			rr.With(app.RequirePermission("update_role")).Patch("/{roleID}", app.UpdateRoleHandler)
			rr.With(app.RequirePermission("delete_role")).Delete("/{roleID}", app.DeleteRoleHandler)
			rr.With(app.RequirePermission("read_role_permissions")).Get("/{roleID}/permissions", app.GetRolePermissionsHandler)
			rr.With(app.RequirePermission("update_role_permissions")).Put("/{roleID}/permissions", app.UpdateRolePermissionsHandler)
		})

		// Permissions
		v1.Route("/permissions", func(pr chi.Router) {
			pr.Use(app.AuthMiddleware, app.RequireInternalRole)
			pr.With(app.RequirePermission("list_permissions")).Get("/", app.ListAllPermissionsHandler)
			pr.With(app.RequirePermission("check_user_permission")).Get("/check/{userID}/{permission}", app.CheckUserPermissionHandler)
		})

		// Administrative Governance (Root Super Admin -> Super Admin -> Admin)
		//
		// RequireInternalRole admits only administrative actors; permissions
		// are the coarse gate; hierarchy and Root protection are decided per
		// target by the governance service under lock. Mutations are rate
		// limited because Super Admin appointment verifies a password.
		v1.Route("/admin-governance", func(ag chi.Router) {
			ag.Use(app.AuthMiddleware, app.RequireInternalRole)

			ag.With(app.RequirePermission("read_administrators")).
				Get("/administrators", app.ListAdministratorsHandler)
			ag.With(app.RequirePermission("read_administrators")).
				Get("/administrators/{userID}/history", app.GetAdministratorHistoryHandler)

			ag.With(app.RateLimitMiddleware).
				Post("/administrators/{userID}/appoint", app.AppointAdministratorHandler)
			ag.With(app.RateLimitMiddleware, app.RequirePermission("demote_administrator")).
				Post("/administrators/{userID}/demote", app.DemoteAdministratorHandler)
			ag.With(app.RateLimitMiddleware, app.RequirePermission("suspend_administrator")).
				Post("/administrators/{userID}/suspend", app.SuspendAdministratorHandler)
			ag.With(app.RateLimitMiddleware, app.RequirePermission("restore_administrator")).
				Post("/administrators/{userID}/restore", app.RestoreAdministratorHandler)
			ag.With(app.RateLimitMiddleware, app.RequirePermission("revoke_administrator")).
				Post("/administrators/{userID}/revoke", app.RevokeAdministratorHandler)

			ag.With(app.RequirePermission("read_accounts")).
				Get("/accounts", app.SearchAccountsHandler)
			ag.With(app.RequirePermission("read_accounts")).
				Get("/accounts/{userID}", app.GetAccountHandler)
		})

		// Audit Logs
		v1.Route("/audit-logs", func(al chi.Router) {
			al.Use(app.AuthMiddleware)

			// POST: Retrieve audit log by ID (context-based only)
			al.With(app.RequirePermission("read_audit_log")).
				Post("/", app.GetAuditLogByIDHandler)

			// POST: Retrieve audit logs for authenticated user
			al.With(app.RequirePermission("read_audit_log")).
				Post("/by-user", app.GetAuditLogByUserIDHandler)

			// POST: Retrieve audit logs by entity ID and entity type ID (context-based only)
			al.With(app.RequirePermission("read_audit_log")).
				Post("/by-entity", app.GetAuditLogByEntityIDHandler)

			// POST: Retrieve audit logs by time range (start, end in RFC3339 format)
			al.With(app.RequirePermission("read_audit_logs_by_time_range")).
				Post("/by-time-range", app.GetAuditLogsByTimeRangeHandler)

			// POST: Restore archived audit logs
			al.With(app.RequirePermission("restore_archived_audit_logs")).
				Post("/archived/restore", app.RestoreArchivedLogsHandler)

			// POST: Retrieve archived audit logs by entity ID and entity type ID (context-based only)
			al.With(app.RequirePermission("read_archived_audit_log")).
				Post("/archived/by-entity", app.GetArchivedAuditLogByEntityHandler)

			// POST: Retrieve archived audit logs by time range
			al.With(app.RequirePermission("read_archived_audit_logs")).
				Post("/archived/by-time-range", app.GetArchivedAuditLogsByTimeRangeHandler)
		})

		// Entity Types
		v1.Route("/entity-types", func(et chi.Router) {
			et.Use(app.AuthMiddleware)

			// GET: Retrieve an entity type by ID (context-based only)
			et.With(app.RequirePermission("read_entity_type")).
				Get("/", app.GetEntityTypeByIDHandler)

			// GET: Retrieve all entity types (audit + permission protected)
			et.With(app.RequirePermission("read_entity_type")).
				Get("/all", app.GetAllEntityTypesHandler)
		})

		// Actions
		v1.Route("/actions", func(act chi.Router) {
			act.Use(app.AuthMiddleware)

			// GET: Retrieve an action by ID (context-based only)
			act.With(app.RequirePermission("read_action")).
				Get("/", app.GetActionByIDHandler)

			// GET: Retrieve all actions (with audit logging)
			act.With(app.RequirePermission("read_action")).
				Get("/all", app.GetAllActionsHandler)
		})

		// Admin Console
		v1.Route("/admin-console", func(ac chi.Router) {
			ac.Use(app.AuthMiddleware)

			ac.With(
				app.RequirePermission(
					permissionReadAdminConsole,
				),
			).Get(
				"/",
				app.GetAdminConsoleOverviewHandler,
			)
		})

        v1.Route("/root-continuity", func(rc chi.Router) {
            rc.Use(app.AuthMiddleware)
            rc.With(app.RateLimitMiddleware).Get("/", app.GetRootContinuityHandler)
            rc.With(app.RateLimitMiddleware).Post("/ceremonies", app.ExecuteRootContinuityHandler)
        })
        v1.Route("/consulting", func(c chi.Router) {
            c.Use(app.AuthMiddleware)
            c.With(app.RateLimitMiddleware).Get("/",app.ConsultingHandler)
            c.With(app.RateLimitMiddleware).Get("/{capability}",app.ConsultingHandler)
            c.With(app.RateLimitMiddleware).Get("/{capability}/{targetID}",app.ConsultingHandler)
        })

        // Public presentation only. No authentication or merchant context.
        v1.Get("/site-configuration", app.GetPublicSiteConfigurationHandler)
        app.registerPublic("GET", "/api/v1/site-configuration")
        v1.Route("/site-identity", func(si chi.Router) {
            si.Use(app.AuthMiddleware, app.RequireInternalRole)
            si.With(app.RequirePermission("read_site_identity")).Get("/", app.GetSiteIdentityHandler)
            si.With(app.RequirePermission("read_site_identity")).Get("/history", app.GetSiteIdentityHistoryHandler)
            si.With(app.RequirePermission("update_site_identity"), app.RateLimitMiddleware).Put("/", app.ReplaceSiteIdentityHandler)
        })

		// Platform Settings
		v1.Route("/platform-settings", func(ps chi.Router) {
			ps.Use(app.AuthMiddleware)

			ps.With(app.RequirePermission("create_platform_setting")).
				Post("/", app.CreatePlatformSettingHandler)

			ps.With(app.RequirePermission("ensure_platform_setting")).
				Post("/ensure", app.EnsurePlatformSettingHandler)

			ps.With(app.RequirePermission("read_platform_setting")).
				Post("/by-key", app.GetPlatformSettingByKeyHandler)

			ps.With(app.RequirePermission("read_platform_setting")).
				Post("/active/by-key", app.GetActivePlatformSettingByKeyHandler)

			ps.With(app.RequirePermission("read_platform_setting")).
				Post("/admin/by-key", app.GetPlatformSettingByKeyIncludingDeletedHandler)

			ps.With(app.RequirePermission("read_platform_setting")).
				Post("/exists/active/by-key", app.ExistsActivePlatformSettingByKeyHandler)

			ps.With(app.RequirePermission("list_platform_settings")).
				Get("/active", app.ListActivePlatformSettingsHandler)

			ps.With(app.RequirePermission("list_platform_settings")).
				Get("/all", app.ListPlatformSettingsHandler)

			ps.With(app.RequirePermission("list_platform_settings")).
				Get("/admin/all", app.ListPlatformSettingsIncludingDeletedHandler)

			ps.With(app.RequirePermission("read_platform_setting")).
				Get("/{platformSettingID}", app.GetPlatformSettingByIDHandler)

			ps.With(app.RequirePermission("read_platform_setting")).
				Get("/admin/{platformSettingID}", app.GetPlatformSettingByIDIncludingDeletedHandler)

			ps.With(app.RequirePermission("update_platform_setting")).
				Patch("/{platformSettingID}/value", app.UpdatePlatformSettingValueHandler)

			// Permission is resolved inside the handler from request body:
			// activate_platform_setting or deactivate_platform_setting.
			ps.Patch("/{platformSettingID}/active", app.SetPlatformSettingActiveHandler)

			ps.With(app.RequirePermission("soft_delete_platform_setting")).
				Delete("/{platformSettingID}/soft-delete", app.SoftDeletePlatformSettingHandler)

			ps.With(app.RequirePermission("hard_delete_platform_setting")).
				Delete("/{platformSettingID}", app.HardDeletePlatformSettingHandler)
		})

		// Platform Setting History
		v1.Route("/platform-setting-history", func(psh chi.Router) {
			psh.Use(app.AuthMiddleware)

			psh.With(
				app.RequirePermission(
					"list_platform_setting_history",
				),
			).Post(
				"/by-key",
				app.ListPlatformSettingHistoryBySettingKeyHandler,
			)

			psh.With(
				app.RequirePermission(
					"list_platform_setting_history",
				),
			).Get(
				"/platform-setting/{platformSettingID}",
				app.ListPlatformSettingHistoryByPlatformSettingIDHandler,
			)

			psh.With(
				app.RequirePermission(
					"read_platform_setting_history",
				),
			).Get(
				"/{platformSettingHistoryID}",
				app.GetPlatformSettingHistoryByIDHandler,
			)
		})

		// Merchants
		v1.Route("/merchants", func(ar chi.Router) {
			ar.Use(app.AuthMiddleware)

			ar.With(app.RequirePermission("read_merchant")).
				Get("/", app.GetMerchantByIDHandler)

			ar.With(app.RequirePermission("update_merchant")).
				Patch("/", app.UpdateMerchantHandler)
		})

		// Merchant Onboarding (Foundation Level 4 — Become a Merchant)
		//
		// Merchant self-service registration is distinct from public Users
		// signup. A signed-in account holder with a public role (consumer or
		// merchant) saves and resumes a registration draft and completes it;
		// completion creates the Merchant and that Merchant's principal-owned
		// canonical Merchant Account atomically. The principal is always the
		// authenticated caller. GET is self-scoped and reports eligibility, so it
		// is not role-restricted. The old one-shot POST returns an explicit 410.
		v1.Route("/merchant-onboarding", func(mo chi.Router) {
            mo.Use(app.AuthMiddleware)
            mo.With(app.RateLimitMiddleware).Post("/", app.OnboardMerchantHandler)

			mo.Get(
				"/registration",
				app.GetOwnMerchantRegistrationHandler,
			)

			mo.With(
				app.RateLimitMiddleware,
				app.RequireRole("consumer", "merchant"),
			).Put(
				"/registration",
				app.SaveOwnMerchantRegistrationHandler,
			)

			mo.With(
				app.RateLimitMiddleware,
				app.RequireRole("consumer", "merchant"),
			).Post(
				"/registration/complete",
				app.CompleteOwnMerchantRegistrationHandler,
			)
		})

		// Account Navigation
		//
		// Self-scoped presentation eligibility for the Adaptable Account Menu.
		// It returns no private registration facts and authorizes nothing;
		// every destination re-authorizes independently.
		v1.Route("/account", func(acct chi.Router) {
			acct.Use(app.AuthMiddleware)

			acct.Get(
				"/navigation",
				app.GetOwnAccountNavigationHandler,
			)
		})

		// Merchant Accounts
		v1.Route("/merchant-accounts", func(ma chi.Router) {
			ma.Use(app.AuthMiddleware)

			// Self-scoped merchant operating-context discovery.
			//
			// This is authenticated but deliberately not governed by the privileged
			// list_merchant_accounts permission. The handler derives user identity
			// exclusively from trusted authentication context and can return only
			// active Merchant Accounts for which that user is the canonical principal.
			ma.Get(
				"/mine",
				app.GetOwnActiveMerchantContextsHandler,
			)

			ma.With(
				app.RequirePermission(
					"read_merchant_account_by_merchant",
				),
			).Post(
				"/by-merchant",
				app.GetMerchantAccountByMerchantIDHandler,
			)

			ma.With(
				app.RequirePermission(
					"read_deleted_merchant_account_by_merchant",
				),
			).Post(
				"/admin/by-merchant",
				app.GetMerchantAccountByMerchantIDIncludingDeletedHandler,
			)

			ma.With(
				app.RequirePermission(
					"read_merchant_account_by_merchant",
				),
			).Post(
				"/exists/by-merchant",
				app.ExistsMerchantAccountByMerchantIDHandler,
			)

			// Permission is resolved inside the handler according to
			// include_deleted:
			// list_merchant_accounts or list_deleted_merchant_accounts.
			ma.With(
				app.PaginationAndFilterMiddleware,
			).Get(
				"/all",
				app.GetAllMerchantAccountsHandler,
			)

			ma.With(
				app.RequirePermission(
					"read_deleted_merchant_account",
				),
			).Get(
				"/admin/{merchantAccountID}",
				app.GetMerchantAccountByIDIncludingDeletedHandler,
			)

			ma.With(
				app.RequirePermission(
					"read_merchant_account",
				),
			).Get(
				"/{merchantAccountID}",
				app.GetMerchantAccountByIDHandler,
			)

			ma.With(
				app.RequirePermission(
					"activate_merchant_account",
				),
			).Patch(
				"/{merchantAccountID}/activate",
				app.ActivateMerchantAccountHandler,
			)

			ma.With(
				app.RequirePermission(
					"suspend_merchant_account",
				),
			).Patch(
				"/{merchantAccountID}/suspend",
				app.SuspendMerchantAccountHandler,
			)

			ma.With(
				app.RequirePermission(
					"close_merchant_account",
				),
			).Patch(
				"/{merchantAccountID}/close",
				app.CloseMerchantAccountHandler,
			)

			ma.With(
				app.RequirePermission(
					"soft_delete_merchant_account",
				),
			).Delete(
				"/{merchantAccountID}/soft-delete",
				app.SoftDeleteMerchantAccountHandler,
			)

			ma.With(
				app.RequirePermission(
					"restore_merchant_account",
				),
			).Patch(
				"/{merchantAccountID}/restore",
				app.RestoreMerchantAccountHandler,
			)

			ma.With(
				app.RequirePermission(
					"hard_delete_merchant_account",
				),
			).Delete(
				"/{merchantAccountID}",
				app.HardDeleteMerchantAccountHandler,
			)
		})

		// Merchant Future Offering Service Terms
		//
		// Service Terms preserve the authoritative overall service-duration
		// lifecycle for individual Future Offerings.
		//
		// These routes remain privileged until canonical Future Offering
		// ownership/delegation enforcement exists for a merchant-facing surface.
		// Merchant actors must not receive these permissions merely because they
		// possess a Future Offering ID.
		v1.Route(
			"/future-offerings/{futureOfferingID}/service-terms",
			func(st chi.Router) {
				st.Use(app.AuthMiddleware)

				st.With(
					app.RequirePermission("propose_merchant_future_offering_service_term"),
				).Post(
					"/",
					app.ProposeMerchantFutureOfferingServiceTermHandler,
				)

				// Static routes must remain before the parameterized service-term route.
				st.With(
					app.RequirePermission("read_merchant_future_offering_service_term"),
				).Get(
					"/current-proposed",
					app.GetCurrentProposedMerchantFutureOfferingServiceTermHandler,
				)

				st.With(
					app.RequirePermission("read_merchant_future_offering_service_term"),
				).Get(
					"/current-established",
					app.GetCurrentEstablishedMerchantFutureOfferingServiceTermHandler,
				)

				st.With(
					app.RequirePermission("list_merchant_future_offering_service_terms"),
				).Get(
					"/timeline",
					app.ListMerchantFutureOfferingServiceTermTimelineHandler,
				)

				st.With(
					app.RequirePermission("read_merchant_future_offering_service_term"),
				).Get(
					"/{serviceTermID}",
					app.GetMerchantFutureOfferingServiceTermHandler,
				)

				st.With(
					app.RequirePermission("update_merchant_future_offering_service_term_proposal"),
				).Put(
					"/{serviceTermID}",
					app.UpdateProposedMerchantFutureOfferingServiceTermHandler,
				)

				st.With(
					app.RequirePermission("establish_merchant_future_offering_service_term"),
				).Post(
					"/{serviceTermID}/establish",
					app.EstablishMerchantFutureOfferingServiceTermHandler,
				)

				st.With(
					app.RequirePermission("replace_merchant_future_offering_service_term"),
				).Post(
					"/{serviceTermID}/replace",
					app.ReplaceEstablishedMerchantFutureOfferingServiceTermHandler,
				)
			},
		)

		// Merchant Future Offering Service Periods
		//
		// Service Period creation and Service Term boundary transitions are
		// service/orchestration-owned capabilities. HTTP exposes privileged
		// observation and historical retrieval only.
		//
		// These routes remain privileged until canonical Future Offering
		// ownership/delegation enforcement exists for a merchant-facing surface.
		// Merchant actors must not receive these permissions merely because they
		// possess a Future Offering ID.
		v1.Route(
			"/future-offerings/{futureOfferingID}/service-periods",
			func(sp chi.Router) {
				sp.Use(app.AuthMiddleware)

				// Static routes must remain before the parameterized
				// service-period route.
				sp.With(
					app.RequirePermission(
						"read_merchant_future_offering_service_period",
					),
				).Get(
					"/current-at",
					app.GetCurrentMerchantFutureOfferingServicePeriodAtDateHandler,
				)

				sp.With(
					app.RequirePermission(
						"list_merchant_future_offering_service_periods",
					),
				).Get(
					"/timeline",
					app.ListMerchantFutureOfferingServicePeriodTimelineHandler,
				)

				sp.With(
					app.RequirePermission(
						"read_merchant_future_offering_service_period",
					),
				).Get(
					"/{servicePeriodID}",
					app.GetMerchantFutureOfferingServicePeriodHandler,
				)
			},
		)

		// Merchant Future Offering Billing Periods
		//
		// Billing Periods are immutable monthly accounting/consumption windows.
		// Creation remains transaction-only and service/orchestration-owned;
		// HTTP exposes privileged observation and historical retrieval only.
		//
		// These routes remain privileged until canonical Future Offering
		// ownership/delegation enforcement exists for a merchant-facing surface.
		// Merchant actors must not receive these permissions merely because they
		// possess a Future Offering ID.
		v1.Route(
			"/future-offerings/{futureOfferingID}/billing-periods",
			func(bp chi.Router) {
				bp.Use(app.AuthMiddleware)

				// Static routes must remain before the parameterized
				// billing-period route.
				bp.With(
					app.RequirePermission(
						"read_merchant_future_offering_billing_period",
					),
				).Get(
					"/current-at",
					app.GetCurrentMerchantFutureOfferingBillingPeriodAtDateHandler,
				)

				bp.With(
					app.RequirePermission(
						"list_merchant_future_offering_billing_periods",
					),
				).Get(
					"/timeline",
					app.ListMerchantFutureOfferingBillingPeriodTimelineHandler,
				)

				bp.With(
					app.RequirePermission(
						"read_merchant_future_offering_billing_period",
					),
				).Get(
					"/service-terms/{serviceTermID}/at",
					app.GetMerchantFutureOfferingBillingPeriodForServiceTermAtDateHandler,
				)

				bp.With(
					app.RequirePermission(
						"list_merchant_future_offering_billing_periods",
					),
				).Get(
					"/service-terms/{serviceTermID}",
					app.ListMerchantFutureOfferingBillingPeriodsForServiceTermHandler,
				)

				bp.With(
					app.RequirePermission(
						"read_merchant_future_offering_billing_period",
					),
				).Get(
					"/{billingPeriodID}",
					app.GetMerchantFutureOfferingBillingPeriodHandler,
				)
			},
		)

		// Merchant Platform Credit Accounts
		//
		// This is a privileged administrative surface. Merchant possession of a
		// merchant account does not itself authorize issuing, listing, correcting,
		// or cancelling platform commercial credit.
		v1.Route("/merchant-platform-credit-accounts", func(mpca chi.Router) {
			mpca.Use(app.AuthMiddleware)

			mpca.With(app.RequirePermission(actionCreateMerchantPlatformCreditAccount)).
				Post("/", app.CreateMerchantPlatformCreditAccountHandler)

			// Keep the more-specific merchant routes before the two-ID route.
			mpca.With(app.RequirePermission(actionListMerchantPlatformCreditAccounts)).
				Get("/merchant/{merchantID}/usable", app.ListCurrentlyUsableMerchantPlatformCreditAccountsHandler)

			mpca.With(app.RequirePermission(actionListMerchantPlatformCreditAccounts)).
				Get("/merchant/{merchantID}", app.ListMerchantPlatformCreditAccountsByMerchantHandler)

			mpca.With(app.RequirePermission(actionReadMerchantPlatformCreditAccount)).
				Get("/merchant/{merchantID}/{merchantPlatformCreditAccountID}", app.GetMerchantPlatformCreditAccountByIDForMerchantHandler)

			mpca.With(app.RequirePermission(actionReadMerchantPlatformCreditAccount)).
				Get("/{merchantPlatformCreditAccountID}", app.GetMerchantPlatformCreditAccountByIDHandler)
		})

		// Merchant Platform Credit Eligible Fee Types
		//
		// Fee-type eligibility is privileged administrative configuration owned by
		// the parent merchant platform credit account. One association is identified
		// by the composite key:
		//
		//	merchantPlatformCreditAccountID + feeType
		//
		// PUT on the collection performs complete atomic replacement of the
		// account's eligibility set. An explicitly supplied empty fee_types array
		// clears that set.
		v1.Route(
			"/merchant-platform-credit-accounts/"+
				"{merchantPlatformCreditAccountID}/eligible-fee-types",
			func(mpce chi.Router) {
				mpce.Use(app.AuthMiddleware)

				mpce.With(
					app.RequirePermission(
						"create_merchant_platform_credit_eligible_fee_type",
					),
				).Post(
					"/",
					app.CreateMerchantPlatformCreditEligibleFeeTypeHandler,
				)

				mpce.With(
					app.RequirePermission(
						"list_merchant_platform_credit_eligible_fee_types",
					),
				).Get(
					"/",
					app.ListMerchantPlatformCreditEligibleFeeTypesHandler,
				)

				mpce.With(
					app.RequirePermission(
						"replace_merchant_platform_credit_eligible_fee_type_set",
					),
				).Put(
					"/",
					app.ReplaceMerchantPlatformCreditEligibleFeeTypeSetHandler,
				)

				mpce.With(
					app.RequirePermission(
						"check_merchant_platform_credit_eligible_fee_type",
					),
				).Get(
					"/{feeType}/check",
					app.CheckMerchantPlatformCreditEligibleFeeTypeHandler,
				)

				mpce.With(
					app.RequirePermission(
						"read_merchant_platform_credit_eligible_fee_type",
					),
				).Get(
					"/{feeType}",
					app.GetMerchantPlatformCreditEligibleFeeTypeHandler,
				)

				mpce.With(
					app.RequirePermission(
						"delete_merchant_platform_credit_eligible_fee_type",
					),
				).Delete(
					"/{feeType}",
					app.DeleteMerchantPlatformCreditEligibleFeeTypeHandler,
				)
			},
		)

		// Merchant Platform Credit Applications
		v1.Route("/merchant-platform-credit-applications", func(mpcap chi.Router) {
			mpcap.Use(app.AuthMiddleware)

			// Keep static routes before the parameterized application-ID route.
			mpcap.With(app.RequirePermission("read_merchant_platform_credit_application")).
				Get(
					"/by-account/{merchantPlatformCreditAccountID}/fee-calculation/{feeCalculationID}",
					app.GetMerchantPlatformCreditApplicationByCreditAccountAndFeeCalculationHandler,
				)

			mpcap.With(app.RequirePermission("list_merchant_platform_credit_applications")).
				Get(
					"/by-account/{merchantPlatformCreditAccountID}",
					app.ListMerchantPlatformCreditApplicationsByCreditAccountHandler,
				)

			mpcap.With(app.RequirePermission("list_merchant_platform_credit_applications")).
				Get(
					"/by-fee-calculation/{feeCalculationID}",
					app.ListMerchantPlatformCreditApplicationsByFeeCalculationHandler,
				)

			mpcap.With(app.RequirePermission("read_merchant_platform_credit_application")).
				Get(
					"/{merchantPlatformCreditApplicationID}",
					app.GetMerchantPlatformCreditApplicationByIDHandler,
				)
		})

		// Merchant Billing Accounts
		//
		// merchant_id is the billing account's canonical primary key, so the
		// per-merchant resource is singular. This surface is privileged and
		// administrative; it does not expose merchant-held funds or payment
		// execution.
		v1.Route(
			"/merchants/{merchantID}/billing-account",
			func(mba chi.Router) {
				mba.Use(app.AuthMiddleware)

				mba.With(
					app.RequirePermission(
						"create_merchant_billing_account",
					),
				).Post(
					"/",
					app.CreateMerchantBillingAccountHandler,
				)

				mba.With(
					app.RequirePermission(
						"read_merchant_billing_account",
					),
				).Get(
					"/",
					app.GetMerchantBillingAccountByMerchantIDHandler,
				)

				mba.With(
					app.RequirePermission(
						"suspend_merchant_billing_account",
					),
				).Patch(
					"/suspend",
					app.SuspendMerchantBillingAccountHandler,
				)

				mba.With(
					app.RequirePermission(
						"reactivate_merchant_billing_account",
					),
				).Patch(
					"/reactivate",
					app.ReactivateMerchantBillingAccountHandler,
				)

				mba.With(
					app.RequirePermission(
						"close_merchant_billing_account",
					),
				).Patch(
					"/close",
					app.CloseMerchantBillingAccountHandler,
				)
			},
		)

		// Merchant Billing Accounts — cross-merchant administrative listing
		v1.Route(
			"/merchant-billing-accounts",
			func(mba chi.Router) {
				mba.Use(app.AuthMiddleware)

				mba.With(
					app.RequirePermission(
						"list_merchant_billing_accounts",
					),
				).Get(
					"/",
					app.ListMerchantBillingAccountsByStatusHandler,
				)
			},
		)

		// Merchant Billable Events
		//
		// Privileged, source-linked commercial-history and reconciliation surface.
		// Creation and lifecycle mutation are not exposed through HTTP. Merchant
		// actors must not receive these permissions unless a future route family has
		// canonical ownership/delegation enforcement and an explicitly approved
		// merchant-facing requirement.
		v1.Route("/merchant-billable-events", func(mbe chi.Router) {
			mbe.Use(app.AuthMiddleware)

			mbe.With(app.RequirePermission("read_merchant_billable_event")).
				Get(
					"/by-future-offering-event/{futureOfferingEventID}",
					app.GetMerchantBillableEventByFutureOfferingEventIDHandler,
				)

			mbe.With(app.RequirePermission("read_merchant_billable_event")).
				Get(
					"/by-subscription-period/{subscriptionPeriodID}",
					app.GetMerchantBillableEventByBillingPeriodIDHandler,
				)

			mbe.With(app.RequirePermission("read_merchant_billable_event")).
				Get(
					"/by-engagement-event/{engagementEventID}",
					app.GetMerchantBillableEventByEngagementEventIDHandler,
				)

			mbe.With(app.RequirePermission("list_merchant_billable_events")).
				Get(
					"/by-merchant/{merchantID}/status",
					app.ListMerchantBillableEventsByMerchantAndStatusHandler,
				)

			mbe.With(app.RequirePermission("list_merchant_billable_events")).
				Get(
					"/by-merchant/{merchantID}",
					app.ListMerchantBillableEventsByMerchantHandler,
				)

			mbe.With(app.RequirePermission("read_merchant_billable_event")).
				Get(
					"/{merchantBillableEventID}",
					app.GetMerchantBillableEventByIDHandler,
				)
		})

		// Merchant Fee Calculations
		//
		// Privileged durable monetary-result history and reconciliation surface.
		// Creation and lifecycle mutation remain Commerce/service orchestration
		// responsibilities and are not exposed through HTTP.
		//
		// Merchant actors must not receive these permissions unless a future route
		// family has canonical ownership/delegation enforcement and an explicitly
		// approved merchant-facing requirement.
		v1.Route("/merchant-fee-calculations", func(mfc chi.Router) {
			mfc.Use(app.AuthMiddleware)

			mfc.With(app.RequirePermission("read_merchant_fee_calculation")).
				Get(
					"/by-billable-event/{billableEventID}/fee-type/{feeTypeID}/active",
					app.GetActiveMerchantFeeCalculationByBillableEventAndFeeTypeHandler,
				)

			mfc.With(app.RequirePermission("list_merchant_fee_calculations")).
				Get(
					"/by-billable-event/{billableEventID}",
					app.ListMerchantFeeCalculationsByBillableEventIDHandler,
				)

			mfc.With(app.RequirePermission("list_merchant_fee_calculations")).
				Get(
					"/by-merchant/{merchantID}/status",
					app.ListMerchantFeeCalculationsByMerchantAndStatusHandler,
				)

			mfc.With(app.RequirePermission("list_merchant_fee_calculations")).
				Get(
					"/by-merchant/{merchantID}",
					app.ListMerchantFeeCalculationsByMerchantHandler,
				)

			mfc.With(app.RequirePermission("read_merchant_fee_calculation")).
				Get(
					"/{merchantFeeCalculationID}",
					app.GetMerchantFeeCalculationByIDHandler,
				)
		})

		// Merchant Invoices
		//
		// Privileged durable commercial-obligation history. Invoice creation,
		// reconciliation, lifecycle mutation, overdue processing, and payment
		// application remain service/orchestration responsibilities.
		//
		// Merchant actors must not receive these permissions unless a future
		// merchant-facing route family has canonical ownership/delegation
		// enforcement and an explicitly approved requirement.
		v1.Route("/merchant-invoices", func(mi chi.Router) {
			mi.Use(app.AuthMiddleware)

			// Invoice numbers are not constrained to URI-segment-safe
			// characters, so lookup uses ?invoice_number=...
			mi.With(app.RequirePermission("read_merchant_invoice")).
				Get(
					"/by-number",
					app.GetMerchantInvoiceByInvoiceNumberHandler,
				)

			mi.With(app.RequirePermission("list_merchant_invoices")).
				Get(
					"/by-merchant/{merchantID}/future-offering/{futureOfferingID}",
					app.ListMerchantInvoicesByMerchantAndFutureOfferingHandler,
				)

			mi.With(app.RequirePermission("list_merchant_invoices")).
				Get(
					"/by-merchant/{merchantID}/status",
					app.ListMerchantInvoicesByMerchantAndStatusHandler,
				)

			mi.With(app.RequirePermission("list_merchant_invoices")).
				Get(
					"/by-merchant/{merchantID}",
					app.ListMerchantInvoicesByMerchantHandler,
				)

			mi.With(app.RequirePermission("read_merchant_invoice")).
				Get(
					"/{merchantInvoiceID}",
					app.GetMerchantInvoiceByIDHandler,
				)
		})

		// Merchant Invoice Items
		//
		// Privileged durable invoice-line history and reconciliation reads.
		// Draft-line insertion/removal and invoice-composition aggregation remain
		// service/orchestration responsibilities and are not exposed through HTTP.
		//
		// Merchant actors must not receive these permissions unless a future
		// merchant-facing route family has canonical ownership/delegation
		// enforcement and an explicitly approved requirement.
		v1.Route("/merchant-invoice-items", func(mii chi.Router) {
			mii.Use(app.AuthMiddleware)

			// Static routes must remain before the parameterized item-ID route.
			mii.With(app.RequirePermission("read_merchant_invoice_item")).
				Get(
					"/by-fee-calculation/{feeCalculationID}",
					app.GetMerchantInvoiceItemByFeeCalculationIDHandler,
				)

			mii.With(app.RequirePermission("list_merchant_invoice_items")).
				Get(
					"/by-invoice/{merchantInvoiceID}",
					app.ListMerchantInvoiceItemsByInvoiceIDHandler,
				)

			mii.With(app.RequirePermission("read_merchant_invoice_item")).
				Get(
					"/{merchantInvoiceItemID}",
					app.GetMerchantInvoiceItemByIDHandler,
				)
		})

		// Merchant Payment Methods
		v1.Route("/merchant-payment-methods", func(mpm chi.Router) {
			mpm.Use(app.AuthMiddleware)

			mpm.With(app.RequirePermission("create_merchant_payment_method")).
				Post("/", app.CreateMerchantPaymentMethodHandler)

			mpm.With(app.RequirePermission("read_default_merchant_payment_method")).
				Get("/default", app.GetDefaultMerchantPaymentMethodHandler)

			mpm.With(app.RequirePermission("list_merchant_payment_methods")).
				Get("/", app.ListMerchantPaymentMethodsHandler)

			mpm.With(app.RequirePermission("read_merchant_payment_method")).
				Get("/{merchantPaymentMethodID}", app.GetMerchantPaymentMethodByIDHandler)

			mpm.With(app.RequirePermission("update_merchant_payment_method")).
				Put("/{merchantPaymentMethodID}", app.UpdateMerchantPaymentMethodHandler)

			mpm.With(app.RequirePermission("set_default_merchant_payment_method")).
				Patch("/{merchantPaymentMethodID}/set-default", app.SetDefaultMerchantPaymentMethodHandler)

			mpm.With(app.RequirePermission("clear_default_merchant_payment_method")).
				Patch("/{merchantPaymentMethodID}/clear-default", app.ClearDefaultMerchantPaymentMethodHandler)

			mpm.With(app.RequirePermission("update_merchant_payment_method_status")).
				Patch("/{merchantPaymentMethodID}/status", app.UpdateMerchantPaymentMethodStatusHandler)

			mpm.With(app.RequirePermission("restore_merchant_payment_method")).
				Patch("/{merchantPaymentMethodID}/restore", app.RestoreMerchantPaymentMethodHandler)

			mpm.With(app.RequirePermission("soft_delete_merchant_payment_method")).
				Delete("/{merchantPaymentMethodID}", app.SoftDeleteMerchantPaymentMethodHandler)
		})

		// Platform-governed merchant Engagement Action catalog.
		v1.With(app.AuthMiddleware, app.RequirePermission("list_engagement_actions")).
			Get("/engagement-actions", app.ListEngagementActionsHandler)

		// Future Offerings
		//
		// Merchant authority is established from the authenticated User's
		// principal_user_id ownership of the selected Merchant's active canonical
		// Merchant Account. X-Merchant-ID selects context but never grants authority.
		v1.Route("/future-offerings", func(fo chi.Router) {
			fo.Use(app.AuthMiddleware)

			fo.With(
				app.RequirePermission(
					"create_merchant_future_offering",
				),
			).Post(
				"/",
				app.CreateMerchantFutureOfferingDraftHandler,
			)

			fo.With(
				app.RequirePermission(
					"list_merchant_future_offerings",
				),
			).Get(
				"/",
				app.ListMerchantFutureOfferingsHandler,
			)

			fo.With(
				app.RequirePermission(
					"read_merchant_future_offering",
				),
			).Get(
				"/{futureOfferingID}",
				app.GetMerchantFutureOfferingHandler,
			)

			fo.With(
				app.RequirePermission(
					"update_merchant_future_offering_draft",
				),
			).Put(
				"/{futureOfferingID}",
				app.UpdateMerchantFutureOfferingDraftHandler,
			)

			fo.With(
				app.RequirePermission(
					"discard_merchant_future_offering_draft",
				),
			).Delete(
				"/{futureOfferingID}",
				app.DiscardMerchantFutureOfferingDraftHandler,
			)

			fo.With(app.RequirePermission("read_merchant_future_offering")).
				Get("/{futureOfferingID}/engagement", app.GetMerchantFutureOfferingEngagementHandler)
			fo.With(app.RequirePermission("update_merchant_future_offering_draft")).
				Put("/{futureOfferingID}/engagement", app.ReplaceMerchantFutureOfferingEngagementHandler)
			fo.With(app.RequirePermission("read_merchant_future_offering")).
				Get("/{futureOfferingID}/readiness", app.GetMerchantFutureOfferingReadinessHandler)
			fo.With(app.RequirePermission("read_merchant_future_offering")).
				Get("/{futureOfferingID}/history", app.ListMerchantFutureOfferingHistoryHandler)

			fo.With(app.RequirePermission("read_merchant_future_offering")).Get("/{futureOfferingID}/publication", app.GetFutureOfferingPublicationHandler)
            fo.With(app.RequirePermission("read_merchant_future_offering")).Get("/{futureOfferingID}/beta-capacity", app.FutureOfferingBetaCapacityHandler)
            fo.With(app.RequirePermission("update_merchant_future_offering_draft")).Put("/{futureOfferingID}/beta-capacity", app.FutureOfferingBetaCapacityHandler)
            fo.With(app.RequirePermission("update_merchant_future_offering_draft")).Post("/{futureOfferingID}/activate", app.ActivateFutureOfferingHandler)
            fo.With(app.RequirePermission("read_merchant_future_offering")).Get("/{futureOfferingID}/preview", app.PreviewFutureOfferingHandler)
            fo.With(app.RequirePermission("read_merchant_future_offering")).Get("/{futureOfferingID}/media", app.GetFutureOfferingMediaHandler)
            fo.With(app.RequirePermission("update_merchant_future_offering_draft")).Post("/{futureOfferingID}/media", app.UploadFutureOfferingMediaHandler)
            fo.With(app.RequirePermission("update_merchant_future_offering_draft")).Put("/{futureOfferingID}/media/{assetID}", app.EditFutureOfferingMediaHandler)
            fo.With(app.RequirePermission("update_merchant_future_offering_draft")).Delete("/{futureOfferingID}/media/{assetID}", app.EditFutureOfferingMediaHandler)
            fo.With(app.RequirePermission("read_merchant_future_offering")).Get("/{futureOfferingID}/media/{assetID}/{surface:merchant}", app.FutureOfferingMediaBytesHandler)
            fo.With(app.RequirePermission("update_merchant_future_offering_draft")).Post("/{futureOfferingID}/{operation:close|brand-visibility}", app.ChangeFutureOfferingPublicationHandler)
		})

		// Public offering/media use explicit publication gates, never merchant permissions.
        v1.Get("/public/brands/{merchantID}", app.ListPublicOfferingsHandler)
        v1.Get("/public/future-offerings", app.ListPublicOfferingsHandler)
        v1.Get("/public/future-offering-search", app.SearchPublicOfferingsHandler)
        v1.Get("/public/future-offering-categories", app.ListPublicFutureOfferingCategoriesHandler)
        v1.Get("/public/future-offerings/{futureOfferingID}", app.GetPublicFutureOfferingHandler)
        v1.Get("/public/future-offerings/{futureOfferingID}/media/{assetID}", app.FutureOfferingMediaBytesHandler)
        app.registerPublic("GET", "/api/v1/public/brands/{merchantID}")
        app.registerPublic("GET", "/api/v1/public/future-offerings")
        app.registerPublic("GET", "/api/v1/public/future-offering-search")
        app.registerPublic("GET", "/api/v1/public/future-offering-categories")
        app.registerPublic("GET", "/api/v1/public/future-offerings/{futureOfferingID}")
        app.registerPublic("GET", "/api/v1/public/future-offerings/{futureOfferingID}/media/{assetID}")

        // Category choices for project creation.
		v1.With(
			app.AuthMiddleware,
			app.RequirePermission("list_categories"),
		).Get(
			"/future-offering-categories",
			app.ListFutureOfferingCategoryOptionsHandler,
		)

		// Categories
		v1.Route("/categories", func(cat chi.Router) {
			cat.Use(app.AuthMiddleware)

			// POST: Create a new category (requires permission)
			cat.With(app.RequirePermission("create_category")).
				Post("/", app.CreateCategoryHandler)

			// PATCH: Update an existing category (requires permission and context-injected ID)
			cat.With(app.RequirePermission("update_category")).
				Patch("/", app.UpdateCategoryHandler)

			// DELETE: Soft-delete a category (context-based only)
			cat.With(app.RequirePermission("soft_delete_category")).
				Delete("/soft-delete", app.DeleteCategoryHandler)

			// GET: Retrieve all categories (requires permission)
			cat.With(app.RequirePermission("list_categories")).
				Get("/all", app.GetAllCategoriesHandler)

			// GET: Retrieve a category by ID (requires permission)
			cat.With(app.RequirePermission("read_category")).
				Get("/by-id", app.GetCategoryByIDHandler)
		})

		// User Notifications (system-managed)
		v1.Route("/user-notifications", func(un chi.Router) {
			un.Use(app.AuthMiddleware) // Require authentication

			// GET: Retrieve user notifications by user ID (admin/internal only)
			un.With(
				app.RequireInternalRole, // super_admin or admin
				app.RequirePermission("read_user_notifications"),
			).Get("/by-user", app.GetUserNotificationByUserIDHandler)
		})

        // AuthMiddleware enforces identity completion; only exact self-service transports are exempt.
        v1.With(app.AuthMiddleware, app.RequireAuthenticatedUser).Get("/my-radar/watches", app.ListConsumerWatchesHandler)
        v1.With(app.AuthMiddleware, app.RequireAuthenticatedUser).Put("/my-radar/watches/{futureOfferingID}", app.SetConsumerWatchHandler)
        v1.With(app.AuthMiddleware, app.RequireAuthenticatedUser).Delete("/my-radar/watches/{futureOfferingID}", app.SetConsumerWatchHandler)

        v1.Route("/user-profile", func(up chi.Router) {
            up.Use(app.AuthMiddleware, app.RequireAuthenticatedUser, app.profileServiceContext)
            up.Get("/self", app.GetOwnUserProfileHandler)
            up.Get("/self/identity", app.GetOwnPublicIdentityHandler)
            up.Get("/self/photo", app.GetOwnProfilePhotoHandler)
            up.With(app.RateLimitMiddleware).Post("/self/photo", app.SaveOwnProfilePhotoHandler)
            up.With(app.RateLimitMiddleware).Delete("/self/photo", app.DeleteOwnProfilePhotoHandler)
            up.With(app.RateLimitMiddleware).Post("/self", app.CreateOwnUserProfileHandler)
            up.With(app.RateLimitMiddleware).Patch("/self", app.UpdateOwnUserProfileHandler)
            up.Get("/self/completeness", app.GetOwnProfileCompletenessHandler)
            up.With(app.RateLimitMiddleware).Get("/handle-availability", app.ProfileHandleAvailabilityHandler)
            up.Get("/by-user", app.GetUserProfileByUserIDHandler)
            up.With(app.RequireInternalRole, app.RequirePermission("update_user_profile")).Patch("/", app.UpdateUserProfileHandler)
            up.With(app.RequireInternalRole, app.RequirePermission("moderate_user_profile")).Patch("/moderate", app.ModerateUserProfileHandler)
            up.With(app.RequireInternalRole, app.RequirePermission("read_user_profiles")).Get("/all", app.ListUserProfilesHandler)
            up.With(app.RequireInternalRole, app.RequirePermission("read_user_profiles")).Get("/search", app.SearchUserProfilesHandler)
            up.With(app.RequireInternalRole, app.RequirePermission("read_reserved_handles")).Get("/reserved-handles", app.GetReservedHandlesHandler)
        })

		// Users
		v1.Route("/users", func(u chi.Router) {
			u.Use(app.AuthMiddleware)

			// Authenticated self-service account closure.
			u.With(
				app.RequirePermission("delete_own_account"),
			).Delete(
				"/",
				app.DeleteMeHandler,
			)

			// Privileged user expulsion.
			u.With(
				app.RequireInternalRole,
				app.RequirePermission("expel_user"),
				app.InjectTargetUserID,
			).Delete(
				"/{userID}",
				app.AdminDeleteUserHandler,
			)
		})

	})

	// JSON 404 for everything else
	r.NotFound(app.NotFoundHandler)

	app.Router = r
	return r
}

func (app *Application) registerPublic(method, path string) {
	app.publicRoutes.add(method, path)
}
