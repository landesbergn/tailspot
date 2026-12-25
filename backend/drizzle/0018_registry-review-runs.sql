CREATE TABLE "registry_review_runs" (
	"run_id" text PRIMARY KEY NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"status" text NOT NULL,
	"review_lines" integer NOT NULL,
	"body" jsonb NOT NULL
);
--> statement-breakpoint
CREATE INDEX "registry_review_runs_created_idx" ON "registry_review_runs" USING btree ("created_at");