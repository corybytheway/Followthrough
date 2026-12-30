// Created by Cory McCabe
import Link from 'next/link';
import { requireChatGPTUser as requireFollowthroughUser } from '@/app/chatgpt-auth';
import { BrandMark } from '@/components/brand-mark';
import { EmailForwarding } from '@/components/email-forwarding';

export const dynamic = 'force-dynamic';
export const metadata = {
  title: 'Email forwarding · Followthrough',
  robots: { index: false, follow: false },
};

export default async function ForwardingPage() {
  const user = await requireFollowthroughUser('/settings/forwarding');
  return (
    <main className="app-shell">
      <header className="app-header">
        <Link href="/today" className="brand">
          <BrandMark />
          Followthrough
        </Link>
        <Link className="forwarding-link" href="/settings">All settings</Link>
      </header>
      <div className="settings-content mx-auto my-8 max-w-xl">
        <p className="mb-3 break-all text-sm text-muted-foreground">
          Signed in as {user.email}
        </p>
        <EmailForwarding />
      </div>
    </main>
  );
}
