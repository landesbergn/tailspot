CREATE TABLE "registry_history" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"icao24" text NOT NULL,
	"registration" text,
	"serial" text,
	"manufacturer_raw" text,
	"model_raw" text,
	"typecode" text,
	"source" text NOT NULL,
	"valid_from" timestamp with time zone,
	"valid_to" timestamp with time zone NOT NULL,
	"ended_reason" text NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
ALTER TABLE "registry" ADD COLUMN "serial" text;--> statement-breakpoint
ALTER TABLE "registry" ADD COLUMN "valid_from" timestamp with time zone;--> statement-breakpoint
CREATE INDEX "registry_history_icao_idx" ON "registry_history" USING btree ("icao24","valid_to");