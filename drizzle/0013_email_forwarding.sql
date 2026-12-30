-- Created by Cory McCabe
CREATE TABLE `email_sender_verifications` (
	`id` text PRIMARY KEY NOT NULL,
	`owner_id` text NOT NULL,
	`sender_hash` text NOT NULL,
	`code_hash` text NOT NULL,
	`issued_at` integer NOT NULL,
	`attempts` integer DEFAULT 0 NOT NULL
);
--> statement-breakpoint
CREATE INDEX `verification_by_owner` ON `email_sender_verifications` (`owner_id`,`issued_at`);--> statement-breakpoint
CREATE INDEX `verification_by_sender` ON `email_sender_verifications` (`sender_hash`,`issued_at`);--> statement-breakpoint
CREATE INDEX `verification_expiry` ON `email_sender_verifications` (`issued_at`);