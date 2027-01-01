// Created by Cory McCabe
import Link from 'next/link';
import { requireChatGPTUser } from '@/app/chatgpt-auth';
import { BrandMark } from '@/components/brand-mark';
import { BasecampSettings } from '@/components/basecamp-settings';
export const dynamic = 'force-dynamic';
export const metadata = {
  title: 'Basecamp · Followthrough',
  robots: { index: false, follow: false },
};

export default async function BasecampPage() {
  const user = await requireChatGPTUser('/settings/basecamp');
  return (
    <main className="app-shell">
      <header className="app-header">
        <Link href="/today" className="brand">
          <BrandMark />
          Followthrough
        </Link>
        <Link href="/settings" className="basecamp-link text-sm">
          All settings
        </Link>
      </header>
      <section className="mx-auto mt-8 max-w-xl rounded-2xl border bg-card p-5 sm:p-7">
        <h1 className="text-2xl font-semibold">Basecamp</h1>
        <p className="mt-1 text-sm text-muted-foreground">
          Signed in as {user.email}
        </p>
        <BasecampSettings />
      </section>
    </main>
  );
}
