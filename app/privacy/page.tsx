import type { Metadata } from "next";
import Link from "next/link";

// Public, signed in or not: Google asks for this page's address before the OAuth app can be published (see "Google
// Calendar" in the README). Keep it true when what Cadence reads, stores or sends changes.

export const metadata: Metadata = { title: "Privacy policy · Cadence" };

export default function PrivacyPage() {
  return (
    <>
      <nav className="nav">
        <Link href="/" className="nav-brand">
          Cadence
        </Link>
      </nav>
      <main className="main">
        <article style={{ maxWidth: 640, margin: "0 auto", display: "flex", flexDirection: "column", gap: "var(--space-4)" }}>
          <header>
            <h1 className="page-title">Privacy policy</h1>
            <p className="text-muted small">Last updated December 28, 2026</p>
          </header>
          <p>
            Cadence is a personal planning app: it keeps your categories, tasks, planned sessions, time logs and notes, and can text you about them. It has no ads,
            and your data is never sold.
          </p>

          <h2>What Cadence reads from Google</h2>
          <p>Only if you connect Google Calendar in Settings, Cadence can:</p>
          <ul>
            <li>see the list of your calendars, so you can pick which ones to use;</li>
            <li>read events on those calendars, to show them and to keep your planned sessions up to date;</li>
            <li>add and move events, when you ask it to in the app, by text or through Claude.</li>
          </ul>

          <h2>What it stores</h2>
          <ul>
            <li>Your account email, and what you enter in Cadence.</li>
            <li>The Google access you gave it, and the name and id of your calendars.</li>
            <li>The title and time of events on the calendar you pick for timeblocks. Events on your other calendars are shown but not saved.</li>
            <li>Your phone number and the texts to and from Cadence, if you turn on texting.</li>
          </ul>
          <p>This is kept in a Supabase database where each account can only read its own data.</p>

          <h2>Who else handles it</h2>
          <p>Cadence uses these services to work, and shares only what each one needs:</p>
          <ul>
            <li>Supabase stores the data, and Vercel runs the website.</li>
            <li>Sendblue delivers texts, which can include your schedule, its event titles and your task names.</li>
            <li>
              Anthropic&apos;s Claude reads texts that Cadence can&apos;t work out by itself, along with the schedule and tasks needed to answer, and anything you add
              with quick capture.
            </li>
            <li>Google Sheets gets your session log, and your texts if you choose that, when you connect a Sheet.</li>
            <li>Claude or another app you connect to your Cadence account can see the data you allow it to.</li>
          </ul>
          <p>
            Cadence&apos;s use of information received from Google APIs follows the{" "}
            <a href="https://developers.google.com/terms/api-services-user-data-policy">Google API Services User Data Policy</a>, including the Limited Use
            requirements. Google data is used only for the features above, never for advertising or to train AI models.
          </p>

          <h2>Removing your data</h2>
          <p>
            <strong>Disconnect</strong> in Settings ends Cadence&apos;s access to Google and deletes the access it stored. You can also remove it from your{" "}
            <a href="https://myaccount.google.com/connections">Google Account</a>. Planned sessions already copied from your calendar stay until they&apos;re deleted.
            To have your account and everything in it deleted, or to ask a question, write to the contact email shown on Google&apos;s permission screen for Cadence.
          </p>
        </article>
      </main>
    </>
  );
}
