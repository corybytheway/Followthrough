// Created by Cory McCabe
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
        <a href="/today" className="brand">
          <BrandMark />
          Followthrough
        </a>
        <a href="/settings">All settings</a>
      </header>
      <section className="mx-auto mt-8 max-w-xl rounded-2xl border bg-background p-6 shadow-sm sm:p-8">
        <h1 className="text-2xl font-semibold">Basecamp</h1>
        <p className="mt-1 text-sm text-muted-foreground">
          Signed in as {user.email}
        </p>
        <BasecampSettings />
      </section>
    </main>
  );
}
