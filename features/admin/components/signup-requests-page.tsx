"use client";

import { PageTitle } from "../../../components/ui/page-title";
import { SignupRequestsPanel } from "./signup-requests-panel";

/** The Sign-up requests screen for executives (administrators have the same list on the Admin page). `canDelete`: the viewer is an administrator. */
export function SignupRequestsPage({ onCount, canDelete = false }: { onCount?: (waiting: number) => void; canDelete?: boolean }) {
  return <section className="section-shell page-section">
    <PageTitle eyebrow="MEMBERSHIP" title="Sign-up requests" text="Approve the people who sign in for the first time, or decline them." />
    <SignupRequestsPanel onCount={onCount} canDelete={canDelete} />
  </section>;
}
