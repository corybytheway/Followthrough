// Created by Cory McCabe
import Link from 'next/link';
import { BrandMark } from '@/components/brand-mark';

export const dynamic = 'force-dynamic';
export const metadata = { alternates: { canonical: '/privacy' } };

export default async function PrivacyPage() {
  return (
    <main className="app-shell">
      <header className="app-header">
        <Link href="/today" className="brand">
          <BrandMark />
          Followthrough
        </Link>
      </header>
      <article className="settings-card beta-data-notice">
        <h1>Data & privacy</h1>
        <h2 id="ai">What we share with OpenAI</h2>
        <p>
          To draft tasks, steps, estimates and suggestions, Followthrough may
          send OpenAI your request, task notes, related tasks and projects,
          dates, time zone and scheduling details. This can include text
          extracted from items you share and the subject and body of emails
          you forward. See the <a href="/terms#ai">AI planning terms</a>.
        </p>
        <p>
          Optional task suggestions use your task completion history, checklist
          progress, and user changes that move a start date later to recognize
          routines and suggest smaller first steps. Automatic calendar movements
          do not count as postponements. Suggestions stay separate from your
          plan until you review them. More/less feedback is private to your
          account and can be reset in Settings.
        </p>
        <p>
          Email forwarding works without access to your mailbox. When enabled,
          Resend receives messages sent to your capture address. For approved
          senders, the subject and message become task input. Resend can deliver
          a confirmation to the sender.
          Followthrough no longer reviews inboxes. Tasks you previously accepted
          stay in your workspace until you delete them.
        </p>
        <p>
          Followthrough’s use and transfer of information received from Google
          APIs adheres to the <a href="https://developers.google.com/terms/api-services-user-data-policy">Google API Services User Data Policy</a>, including
          its Limited Use requirements. We do not sell Google data or use it for advertising or to train generalized AI models. OpenAI requests use <code>store: false</code>. This
          disables response application-state storage. It does not establish
          Zero Data Retention. OpenAI may retain content in abuse-monitoring
          logs according to your organization’s applicable controls and
          policies.{' '}
          <a href="https://developers.openai.com/api/docs/guides/your-data">
            OpenAI data controls
          </a>
          .
        </p>
        <p>
          Followthrough uses your ChatGPT sign-in ID to keep your workspace
          separate from other accounts. Your tasks, projects, work hours, and
          imported busy periods are stored for your account.
        </p>
        <p>
          If you connect Google Calendar, Followthrough stores your connection
          token encrypted, reads the calendars you select to find busy time, and
          writes its task blocks to the Google calendar you choose and own,
          including your primary calendar. Optional
          iCloud and Zoho calendar credentials are also stored encrypted and
          used to read the calendars you select. Background planning can run
          while the site is closed. You can disconnect in Settings or revoke
          access in <a href="https://myaccount.google.com/connections">Google Account connections</a>.
        </p>
        <p>
          When you connect Basecamp, Followthrough stores your credentials
          encrypted. It reads your projects and Card Tables, sends the task
          details you review, and checks linked cards for completion in the
          background. For steps it sends, Followthrough saves the linked IDs and
          last shared checkmark so checking or unchecking a step in either app
          updates the other. Your team can see these changes in Basecamp.
          Original input is optional. Until the transfer or task finishes,
          Followthrough keeps an encrypted copy of the approved checklist to
          retry interrupted sends. Disconnecting removes your credentials,
          pending checklists and links. Cards stay in Basecamp.
        </p>
        <p>
          You can export your workspace as JSON in Settings. Beta invitees can
          erase their Followthrough data there; the app also attempts to remove
          its Google task blocks. The site owner must separately remove your
          invitation to revoke access to the site.
        </p>
        <p>
          For questions or a manual data request, contact{' '}
          <a href="mailto:hello@ethosapps.dev">hello@ethosapps.dev</a>.
        </p>
        <Link href="/settings">Back to Settings</Link>
      </article>
    </main>
  );
}
