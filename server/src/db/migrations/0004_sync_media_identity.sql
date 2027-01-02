-- All statements run in the migration transaction. Prevent concurrent writes
-- between duplicate recovery and installing the unique constraints.
LOCK TABLE "tracking", "favorites", "history" IN ACCESS EXCLUSIVE MODE;
--> statement-breakpoint
CREATE TABLE "sync_identity_conflicts" (
  "id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
  "user_id" uuid NOT NULL CONSTRAINT "sync_identity_conflicts_user_id_users_id_fk" REFERENCES "users"("id") ON DELETE CASCADE,
  "source_table" varchar(16) NOT NULL,
  "original_id" uuid NOT NULL,
  "original_row" jsonb NOT NULL,
  "archived_at" timestamp DEFAULT now() NOT NULL
);
--> statement-breakpoint
-- Preserve every displaced row for operator recovery. The current position
-- is the newest one (UUID is a stable tie-breaker); favorites retain the
-- original creation time. Never collapse across source or media type.
WITH ranked AS (
  SELECT "id", row_number() OVER (
    PARTITION BY "user_id", "media_type", "plugin_id", "media_id"
    ORDER BY "updated_at" DESC, "id" DESC
  ) AS rn FROM "tracking"
), removed AS (
  DELETE FROM "tracking" AS t USING ranked AS r
  WHERE t."id" = r."id" AND r.rn > 1 RETURNING t.*
)
INSERT INTO "sync_identity_conflicts" ("user_id", "source_table", "original_id", "original_row")
SELECT r."user_id", 'tracking', r."id", to_jsonb(r) FROM removed AS r;
--> statement-breakpoint
WITH ranked AS (
  SELECT "id", row_number() OVER (
    PARTITION BY "user_id", "media_type", "plugin_id", "media_id"
    ORDER BY "created_at" ASC, "id" ASC
  ) AS rn FROM "favorites"
), removed AS (
  DELETE FROM "favorites" AS f USING ranked AS r
  WHERE f."id" = r."id" AND r.rn > 1 RETURNING f.*
)
INSERT INTO "sync_identity_conflicts" ("user_id", "source_table", "original_id", "original_row")
SELECT r."user_id", 'favorites', r."id", to_jsonb(r) FROM removed AS r;
--> statement-breakpoint
ALTER TABLE "tracking" ADD COLUMN "position" double precision;
--> statement-breakpoint
ALTER TABLE "tracking" DROP CONSTRAINT IF EXISTS "user_media_tracking_unique";
--> statement-breakpoint
ALTER TABLE "tracking" ADD CONSTRAINT "user_media_tracking_unique"
  UNIQUE ("user_id", "media_type", "plugin_id", "media_id");
--> statement-breakpoint
ALTER TABLE "favorites" DROP CONSTRAINT IF EXISTS "user_media_favorites_unique";
--> statement-breakpoint
ALTER TABLE "favorites" ADD CONSTRAINT "user_media_favorites_unique"
  UNIQUE ("user_id", "media_type", "plugin_id", "media_id");
--> statement-breakpoint
ALTER TABLE "history" DROP CONSTRAINT IF EXISTS "user_media_chapter_history_unique";
--> statement-breakpoint
ALTER TABLE "history" ADD CONSTRAINT "user_media_chapter_history_unique"
  UNIQUE ("user_id", "media_type", "plugin_id", "media_id", "chapter_id");
