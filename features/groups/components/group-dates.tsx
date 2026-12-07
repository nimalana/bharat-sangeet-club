"use client";

import { useEffect, useRef } from "react";
import { listGroupEvents } from "../../../lib/api/groups";
import type { ClubEvent } from "../../../lib/db";
import { formatDate } from "../../../lib/format";
import { useQuery } from "../../../lib/hooks/use-query";
import { Button } from "../../../components/ui/button";
import { ErrorBlock } from "../../../components/ui/error-block";
import { LoadErrorBanner } from "../../../components/ui/load-error";
import { SkeletonRows } from "../../../components/ui/skeleton";
import type { GroupDateActions } from "../model";

const timeOf = (value: string) => new Date(value).toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit" });
const startOfToday = () => { const day = new Date(); day.setHours(0, 0, 0, 0); return day.toISOString(); };

/**
 * The Dates tab: this group's upcoming dates (from the start of today, soonest first), read when the tab is opened and remembered for the
 * next visit (key "group-dates:<id>"). A club manager (`manage`) also gets Edit and Remove on each date: the calendar's own form and its
 * question before a removal. The list is read again whenever a date changed anywhere (`manage.version`). Adding a date stays on the Calendar.
 */
export function GroupDates({ userId, group, manage }: { userId: string; group: { id: number; name: string }; manage?: GroupDateActions }) {
  const { data, loading, failed, retry, refetch } = useQuery<ClubEvent[]>({ userId, key: `group-dates:${group.id}`, load: () => listGroupEvents(group.id, startOfToday()) });
  const version = manage?.version;
  const seenVersion = useRef(version);
  useEffect(() => {
    if (seenVersion.current === version) return;
    seenVersion.current = version;
    void refetch();
  }, [version, refetch]);
  return <section className="group-dates">
    <div className="dashboard-section-title"><h2>Dates</h2><span>Upcoming</span></div>
    {loading ? <SkeletonRows rows={3} label="Loading the dates" /> : failed && data === undefined ? <ErrorBlock message="The dates could not be loaded." onRetry={() => void retry()} role="alert" /> : <>
      {failed && <LoadErrorBanner message="The dates could not be refreshed, so they may be out of date." onRetry={() => void retry()} />}
      {data?.length ? <ul className="group-date-list">{data.map((item) => <li key={item.id}>
        <span className="group-date-when">{formatDate(item.starts_at)} · {timeOf(item.starts_at)}</span>
        <b>{item.title}</b>
        {item.location && <small>{item.location}</small>}
        {item.description && <p>{item.description}</p>}
        {manage && <div className="mt-2 flex flex-wrap gap-2">
          <Button size="sm" variant="ghost" onClick={() => manage.onEdit(item)} aria-label={`Edit ${item.title}`}>Edit</Button>
          <Button size="sm" variant="ghost" className="!text-[#8b2832]" onClick={() => void manage.onRemove(item.id, item.title)} aria-label={`Remove ${item.title}`}>Remove</Button>
        </div>}
      </li>)}</ul> : <p className="workspace-empty">No upcoming dates for {group.name} yet.</p>}
    </>}
  </section>;
}
