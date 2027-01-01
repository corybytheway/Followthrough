CREATE TABLE `basecamp_connections` (
	`owner_id` text PRIMARY KEY NOT NULL,
	`registration` text,
	`credentials` text,
	`state_hash` text,
	`state_expires` integer
);
--> statement-breakpoint
CREATE TABLE `basecamp_links` (
	`owner_id` text NOT NULL,
	`task_id` text NOT NULL,
	`local_project` text,
	`account_id` text NOT NULL,
	`project_id` text NOT NULL,
	`board_id` text,
	`card_id` text,
	`phase` text NOT NULL,
	`pending_completion` text,
	`linked_at` integer NOT NULL,
	`next_check` integer NOT NULL,
	`etag` text,
	`problem` text,
	PRIMARY KEY(`owner_id`, `task_id`)
);
--> statement-breakpoint
CREATE UNIQUE INDEX `basecamp_card` ON `basecamp_links` (`owner_id`,`account_id`,`card_id`);--> statement-breakpoint
CREATE INDEX `basecamp_due` ON `basecamp_links` (`phase`,`next_check`);--> statement-breakpoint
CREATE TABLE `basecamp_locks` (
	`owner_id` text PRIMARY KEY NOT NULL,
	`token` text NOT NULL,
	`expires_at` integer NOT NULL
);
