import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { getPlans, requireAdmin } from "@/lib/queries";
import { getActivity, getUserDetail, getUserLines, pageFrom } from "@/lib/dashboard-queries";
import { handleSchema } from "@/lib/schemas";
import { Avatar } from "@/components/Avatar";
import { IntentLink } from "@/components/IntentLink";
import { InfoTip } from "@/components/InfoTip";
import { ActivityList } from "@/components/dashboard/ActivityList";
import { RoleSelect } from "@/components/dashboard/RoleSelect";
import { UserPlanForm } from "@/components/dashboard/UserPlanForm";
import { SuspendForm, UnsuspendForm } from "@/components/dashboard/SuspendControls";
import { Empty, Pagination, SectionTitle, StatusPill, SuspendedPill } from "@/components/dashboard/ui";
import { timeAgo, tomorrowDate, truncate } from "@/lib/format";

export const metadata: Metadata = { title: "Person" };

const ACTIVITY_PAGE = 10;

const PROVIDERS: Record<string, string> = { google: "Google", email: "Email link" };
const SIGN_IN_ACTIONS: Record<string, string> = { login: "Signed in", logout: "Signed out", user_signedup: "Signed up" };

/** "14 Nov 2026, 9:05 pm · 3 days ago", in India time. */
function When({ iso }: { iso: string | null | undefined }) {
  if (!iso) return <span className="text-faint">Never</span>;
  const exact = new Date(iso).toLocaleString("en-IN", {
    day: "numeric",
    month: "short",
    year: "numeric",
    hour: "numeric",
    minute: "2-digit",
    timeZone: "Asia/Kolkata",
  });
  return (
    <time dateTime={iso}>
      {exact} <span className="text-faint">· {timeAgo(iso)}</span>
    </time>
  );
}

function Facts({ rows }: { rows: [string, React.ReactNode][] }) {
  return (
    <dl className="divide-y divide-black/[.06]">
      {rows.map(([label, value]) => (
        <div key={label} className="grid grid-cols-[minmax(0,42%)_1fr] gap-3 px-4 py-[10px] text-sm">
          <dt className="text-faint">{label}</dt>
          <dd className="min-w-0 break-words text-ink">{value}</dd>
        </div>
      ))}
    </dl>
  );
}

export default async function PersonPage({
  params,
  searchParams,
}: {
  params: Promise<{ handle: string }>;
  searchParams: Promise<{ page?: string }>;
}) {
  const [{ handle: raw }, sp] = await Promise.all([params, searchParams]);
  const viewer = await requireAdmin();
  const parsed = handleSchema.safeParse(decodeURIComponent(raw));
  if (!parsed.success) notFound();
  const person = await getUserDetail(parsed.data);
  if (!person) notFound();

  const page = pageFrom(sp.page);
  const [lines, activity, plans] = await Promise.all([
    getUserLines(person.id),
    getActivity("all", page, ACTIVITY_PAGE, person.id),
    getPlans(true),
  ]);
  const s = person.suspension;
  const isSelf = person.id === viewer.id;
  const c = person.counts;
  const tomorrow = tomorrowDate();

  return (
    <div className="space-y-10">
      <div>
        <IntentLink href="/dashboard/users" className="text-[13px] font-medium">
          ← Everyone
        </IntentLink>
        <div className="mt-4 flex flex-wrap items-center gap-4">
          <Avatar url={person.avatar_url} handle={person.handle} size={56} />
          <div className="min-w-0">
            <h2 className="font-serif text-xl font-semibold text-ink">
              {person.display_name || `@${person.handle}`}{" "}
              {s?.active && <SuspendedPill until={s.until} />}
            </h2>
            <p className="text-sm text-faint">
              @{person.handle} · {person.role === "admin" ? "Admin" : person.role === "author" ? "Verified author" : "Reader"}
              {!person.onboarded && " · hasn't finished signing up"} ·{" "}
              <Link href={`/u/${person.handle}`}>Public profile</Link>
            </p>
          </div>
        </div>
        {person.bio && <p className="mt-3 max-w-[640px] text-sm text-muted">{person.bio}</p>}
      </div>

      {s?.active && (
        <section className="card border-[#7A2E1C]/30 bg-[#F4E1DC]/40 px-5 py-5" aria-labelledby="suspension">
          <h2 id="suspension" className="eyebrow mb-2 !text-[#7A2E1C]">
            Suspended
          </h2>
          <p className="text-sm text-ink">
            Since <When iso={s.since} />
            {s.by && <> by @{s.by}</>}. {s.until ? <>Ends <When iso={s.until} />.</> : "Until an admin lifts it."}
          </p>
          <p className="mt-2 text-sm text-muted">
            Reason they see: <span className="text-ink">&ldquo;{s.reason}&rdquo;</span>
          </p>
          {s.lines_hidden > 0 && (
            <p className="mt-2 text-sm text-muted">
              {s.lines_hidden} {s.lines_hidden === 1 ? "line was" : "lines were"} hidden with it.
            </p>
          )}
          <div className="mt-4">
            <UnsuspendForm handle={person.handle} hiddenLines={s.lines_hidden} />
          </div>
        </section>
      )}

      <div className="grid gap-6 desk:grid-cols-2">
        <section aria-labelledby="account">
          <SectionTitle>
            <span id="account" className="inline-flex items-center gap-1">
              Account
              <InfoTip title="Private to admins" art="shield">
                Only admins see this. Opening this page is noted in the activity log, because it shows their email address.
              </InfoTip>
            </span>
          </SectionTitle>
          <div className="card">
            <Facts
              rows={[
                ["Email", person.account?.email ?? <span className="text-faint">Not known</span>],
                ["Signs in with", PROVIDERS[person.account?.provider ?? ""] ?? person.account?.provider ?? "Unknown"],
                ["Signed up", <When key="up" iso={person.account?.signed_up_at ?? person.joined_at} />],
                ["Last signed in", <When key="last" iso={person.account?.last_sign_in_at} />],
                ["Email confirmed", person.account?.email_confirmed_at ? <When key="conf" iso={person.account.email_confirmed_at} /> : "No"],
              ]}
            />
          </div>
        </section>

        <section aria-labelledby="on-then-what">
          <SectionTitle>
            <span id="on-then-what">On Then What</span>
          </SectionTitle>
          <div className="card">
            <Facts
              rows={[
                ["Plan", <>{person.plan_name ?? person.plan_id}{person.plan_expires_at && <span className="text-faint"> · ends {new Date(person.plan_expires_at).toLocaleDateString("en-IN", { day: "numeric", month: "short", year: "numeric", timeZone: "Asia/Kolkata" })}</span>}</>],
                ["Invited by", person.invited_by ? <Link href={`/dashboard/users/${person.invited_by}`}>@{person.invited_by}</Link> : "Nobody (joined directly)"],
                ["Lines written", c.lines_written],
                ["Stories started", c.stories_started],
                ["Waiting for approval", c.lines_pending],
                ["Hidden lines", c.lines_hidden],
                ["Votes cast", c.votes_cast],
                ["Following", `${c.following} ${c.following === 1 ? "story" : "stories"}`],
                ["Reports they made", c.reports_made],
                ["Reports on their lines", c.reports_against],
                ["Invites sent", c.invites_sent],
              ]}
            />
          </div>
        </section>
      </div>

      <section aria-labelledby="sign-ins">
        <SectionTitle>
          <span id="sign-ins">Sign-ins</span>
        </SectionTitle>
        {!person.sign_ins_known ? (
          <Empty>The sign-in log isn&apos;t available here. Last sign-in is shown above.</Empty>
        ) : person.sign_ins.length === 0 ? (
          <Empty>No sign-ins recorded yet.</Empty>
        ) : (
          <ol className="card divide-y divide-black/[.06]">
            {person.sign_ins.map((e, i) => (
              <li key={`${e.at}-${i}`} className="flex flex-wrap items-baseline justify-between gap-2 px-4 py-[10px] text-sm">
                <span className="text-ink">{SIGN_IN_ACTIONS[e.action] ?? e.action}</span>
                <span className="text-xs">
                  <When iso={e.at} />
                </span>
              </li>
            ))}
          </ol>
        )}
      </section>

      <section aria-labelledby="lines">
        <SectionTitle>
          <span id="lines">Recent lines</span>
        </SectionTitle>
        {lines.length === 0 ? (
          <Empty>No lines yet.</Empty>
        ) : (
          <ul className="card divide-y divide-black/[.06]">
            {lines.map((l) => (
              <li key={l.id} className="px-4 py-3">
                <p className="font-serif text-[15px] leading-snug text-ink">
                  {l.story ? (
                    <IntentLink href={`/s/${l.story.slug}/${l.id}`} className="text-ink hover:text-gold">
                      {truncate(l.text, 160)}
                    </IntentLink>
                  ) : (
                    truncate(l.text, 160)
                  )}
                </p>
                <p className="mt-1 flex flex-wrap items-center gap-2 text-xs text-faint">
                  <span>
                    {l.parent_id ? "in" : "opened"} {l.story ? `“${l.story.title}”` : "a story"} · {timeAgo(l.created_at)}
                  </span>
                  {l.status !== "published" && <StatusPill status={l.status === "pending" ? "pending" : "rejected"} />}
                  {l.hidden && <span className="badge-muted">Hidden</span>}
                </p>
              </li>
            ))}
          </ul>
        )}
      </section>

      {person.invitees.length > 0 && (
        <section aria-labelledby="invitees">
          <SectionTitle>
            <span id="invitees">People they invited</span>
          </SectionTitle>
          <ul className="card flex flex-wrap gap-x-5 gap-y-2 px-4 py-3 text-sm">
            {person.invitees.map((p) => (
              <li key={p.handle}>
                <IntentLink href={`/dashboard/users/${p.handle}`}>@{p.handle}</IntentLink>{" "}
                <span className="text-xs text-faint">{timeAgo(p.joined_at)}</span>
              </li>
            ))}
          </ul>
        </section>
      )}

      <section aria-labelledby="activity">
        <SectionTitle>
          <span id="activity">Activity</span>
        </SectionTitle>
        <p className="mb-3 text-xs text-faint">What they did, and what was done to their account, newest first.</p>
        {activity.rows.length === 0 ? (
          <Empty>Nothing yet.</Empty>
        ) : (
          <>
            <ActivityList rows={activity.rows} />
            <Pagination page={page} total={activity.total} pageSize={ACTIVITY_PAGE} basePath={`/dashboard/users/${person.handle}`} params={{}} />
          </>
        )}
      </section>

      <section aria-labelledby="manage">
        <SectionTitle>
          <span id="manage">Role and plan</span>
        </SectionTitle>
        <div className="card space-y-3 px-4 py-4">
          <RoleSelect handle={person.handle} role={person.role} isSelf={isSelf} idPrefix="p" />
          <UserPlanForm
            handle={person.handle}
            plan={person.plan_id}
            expiresAt={person.plan_expires_at}
            plans={plans.map((p) => ({ id: p.id, name: p.name }))}
            idPrefix="p"
          />
        </div>
      </section>

      {!s?.active && (
        <section aria-labelledby="suspend">
          <SectionTitle>
            <span id="suspend" className="inline-flex items-center gap-1">
              Suspend
              <InfoTip title="What suspending does" art="shield">
                They keep their account and can still read, but can&apos;t write, edit, vote, follow, report, invite or change their profile
                until it ends. You can lift it at any time.
              </InfoTip>
            </span>
          </SectionTitle>
          <div className="card px-4 py-4">
            {isSelf ? (
              <p className="text-sm text-faint">You can&apos;t suspend yourself.</p>
            ) : person.role === "admin" ? (
              <p className="text-sm text-faint">Admins can&apos;t be suspended. Change their role first.</p>
            ) : (
              <SuspendForm handle={person.handle} visibleLines={c.lines_visible} minDate={tomorrow} />
            )}
          </div>
        </section>
      )}
    </div>
  );
}
