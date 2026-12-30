-- Created by Cory McCabe
CREATE TABLE `email_forwarding_senders` (
	`sender` text PRIMARY KEY NOT NULL,
	`owner_id` text NOT NULL,
	`approved_at` integer NOT NULL
);
--> statement-breakpoint
CREATE INDEX `forwarding_sender_owner` ON `email_forwarding_senders` (`owner_id`);