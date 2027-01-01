-- Created by Cory McCabe
CREATE TABLE `testflight_memberships` (
	`proof_hash` text PRIMARY KEY NOT NULL,
	`owner_id` text NOT NULL,
	`expires_at` integer NOT NULL
);
--> statement-breakpoint
CREATE INDEX `testflight_memberships_owner` ON `testflight_memberships` (`owner_id`,`expires_at`);
