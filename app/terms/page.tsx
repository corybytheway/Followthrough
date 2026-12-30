// Created by Cory McCabe
export default function Page() {
  return (
    <main className="app-shell">
      <article className="settings-card beta-data-notice">
        <h1>Followthrough terms of use</h1>
        <h2 id="ai">AI planning</h2>
        <p>
          Followthrough uses OpenAI to turn what you share into tasks, steps,
          time estimates and suggestions. When you use these features, you
          authorize Followthrough to send OpenAI the information needed to
          plan your work. This can include text from shared content and emails
          you forward. Only share material you have permission to send.
        </p>
        <p>
          Check important details, especially deadlines. AI can make mistakes.
          See <a href="/privacy#ai">what we share with OpenAI</a>.
        </p>
        <h2>Membership and deletion</h2>
        <p>
          Where memberships are available, your first saved task starts 30 days
          of Pro. The trial ends automatically. Monthly and Annual subscriptions renew through
          Apple until canceled. Lifetime is a single purchase. Manage or cancel
          subscriptions in your Apple Account. Deleting Followthrough or your
          account does not cancel an Apple subscription. You can delete your
          account in Settings. Apple’s <a href="https://www.apple.com/legal/internet-services/itunes/dev/stdeula/">standard license agreement</a> applies to the app.
        </p>
        <p>Use an account you control and only submit content you have permission to share. You retain ownership of your content.</p>
      </article>
    </main>
  );
}
