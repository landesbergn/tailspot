CREATE TABLE "registry_change_log" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"run_id" text NOT NULL,
	"at" timestamp with time zone DEFAULT now() NOT NULL,
	"icao24" text NOT NULL,
	"kind" text NOT NULL,
	"rule" text NOT NULL,
	"before" jsonb,
	"after" jsonb NOT NULL
);
--> statement-breakpoint
CREATE INDEX "registry_change_log_run_idx" ON "registry_change_log" USING btree ("run_id");--> statement-breakpoint
CREATE INDEX "registry_change_log_icao_idx" ON "registry_change_log" USING btree ("icao24","at");