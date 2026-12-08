'use client';
import { useMemo, type CSSProperties } from 'react';
import { usePathname, useRouter, useSearchParams } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { DateTime } from 'luxon';
import { getDisplayBoards } from '@/app/supaApi/server/dashboard/displayBoards';
import { getDashboardViewerSummary } from '@/app/supaApi/server/dashboard/dashboardSchool';
import { buildStandingsWall, formatPoints, parseTimeframeSetting, type DisplayRow, type StandingsWallData, type WallPanel } from '@/app/dashboard/featured/screens/displayData';
import type { DisplayEvent, DisplayTimeframe } from '@/app/supaApi/universal/displayTypes';
import { displayRankTier } from '@/lib/rankTier';
import { useDashboardSchool } from '@/app/dashboard/useDashboardSchool';
import { useScoreSignal } from './useScoreSignal';
import { WallStage, useWall } from './WallStage';
import { MessageScene } from './ExtraScenes';
import { WallControls } from './WallControls';
import { chipColors } from './chipColor';
import '@/app/dashboard/standings-wall.css';

/** Upcoming events past this many collapse into a "+N more" line, so the column never scrolls. */
const MAX_EVENTS = 14;
/** The same, when the month board shares the column. */
const MAX_EVENTS_WITH_MONTH = 7;
/** Panels per line in a band. More wrap onto another line, and every panel line gets shorter rows. */
const MAX_COLUMNS = 5;
const panelLines = (n: number) => Math.ceil(n / MAX_COLUMNS);

/**
 * The whole-school board: every published board on one static page, for a large screen read up
 * close. Overall on the left, point categories and grades in the middle, upcoming events on the
 * right. Nothing rotates or scrolls; it renders exactly the DISPLAY payload (getDisplayBoards).
 */
export function StandingsWall({ queryName }: { queryName: string }) {
  const router = useRouter();
  const pathname = usePathname();
  const params = useSearchParams();
  const setting = parseTimeframeSetting(params.get('timeframe'));
  const timeframe = setting.kind === 'pinned' ? setting.id : null;
  // Keep the choice in the URL (with ?school= and ?mode=), so a reload or a kiosk restart keeps it.
  const chooseTimeframe = (id: number | null) => {
    const next = new URLSearchParams(params.toString());
    next.set('timeframe', id === null ? 'active' : String(id));
    router.replace(`${pathname}?${next.toString()}`);
  };
  // A paired display has nobody at it to choose, so it never stops at the setup step.
  const viewer = useQuery({ queryKey: ['dashboardViewer'], queryFn: () => getDashboardViewerSummary(), staleTime: 5 * 60_000 });
  const needsSetup = setting.kind === 'unset' && viewer.data?.kind === 'staff';
  const queryClient = useQueryClient();
  const { schoolId } = useDashboardSchool();
  const query = useQuery({ queryKey: [queryName, schoolId, timeframe], enabled: schoolId !== null, queryFn: async () => {
    const data = await getDisplayBoards(schoolId, timeframe);
    if (!data) throw new Error('No dashboard data available');
    return data;
  }, refetchInterval: 60_000 });
  useScoreSignal(schoolId, () => void queryClient.invalidateQueries({ queryKey: [queryName] }));


  const data = query.data;
  const wall = useMemo(() => (data ? buildStandingsWall(data) : undefined), [data]);

  if (!data || !wall) return (
    <WallStage term={null}>
      <div className="hb-scene">
        <MessageScene
          heading={query.isError ? 'We’ll be right back.' : 'A whole school of achievement.'}
          sub={query.isError ? 'Check the connection or try again.' : 'Loading the latest standings…'}
        >
          {query.isError && <button className="hb-btn" onClick={() => void query.refetch()}>Retry</button>}
        </MessageScene>
      </div>
    </WallStage>
  );

  if (needsSetup) return (
    <WallStage term={null}>
      <div className="hb-scene"><TimeframeSetup timeframes={data.timeframes} onChoose={chooseTimeframe} /></div>
    </WallStage>
  );

  const term = data.timeframes.find(t => t.id === data.timeframeId)?.name ?? null;
  const nothing = !wall.overall.length && !wall.categories.length && !wall.grades.length;
  const message = data.timeframeId === null
    ? { heading: 'A new term is about to begin.', sub: 'Student achievements will appear as points are earned.' }
    : nothing ? { heading: 'Your story starts here.', sub: 'Student achievements will appear as points are earned.' } : null;
  const controls = <WallControls timeframes={data.timeframes} timeframe={timeframe} onTimeframe={chooseTimeframe} backLabel="All dashboards" />;

  if (message) return (
    <WallStage term={term} status={query.isError ? 'offline' : 'live'}>
      <div className="hb-scene"><MessageScene heading={message.heading} sub={message.sub} /></div>
      {controls}
    </WallStage>
  );

  return (
    <WallStage term={term} status={query.isError ? 'offline' : 'live'} dense>
      <StandingsBoard wall={wall} />
      {controls}
    </WallStage>
  );
}

/** The board itself, inside a dense WallStage. Pure: renders `wall` and nothing else. */
export function StandingsBoard({ wall }: { wall: StandingsWallData }) {
  return (
    <div className="hb-scene hbd">
      <StatusMark />
      <div className="hbd-grid">
        <div className="hbd-col">
          <section className="hbd-panel hbd-overall" aria-label="Overall leaders">
            <PanelHead title="Overall leaders" />
            {wall.overall.length
              ? <Rows rows={wall.overall} showGrade featured />
              : <p className="hbd-empty">The overall standings will appear as points are earned.</p>}
            <RankKey />
          </section>
          {wall.climbers.length > 0 && <Climbers rows={wall.climbers} />}
        </div>
        <div className="hbd-main" data-compact={panelLines(wall.categories.length) + panelLines(wall.grades.length) > 2 ? '' : undefined}>
          {wall.categories.length > 0 && <Band label="Point categories" panels={wall.categories} showGrade />}
          {wall.grades.length > 0 && <Band label="Grades" panels={wall.grades} showGrade={false} />}
          {!wall.categories.length && !wall.grades.length && (
            <p className="hbd-empty hbd-main-empty">Category and grade standings will appear as points are earned.</p>
          )}
        </div>
        <div className="hbd-col">
          {wall.monthGain && (
            <section className="hbd-panel hbd-month" aria-label={wall.monthGain.title}>
              <PanelHead title={wall.monthGain.title} />
              <p className="hbd-events-sub">Points earned in the last 30 days</p>
              <Rows rows={wall.monthGain.rows} showGrade />
            </section>
          )}
          <Events events={wall.events} categoryById={wall.categoryById} max={wall.monthGain ? MAX_EVENTS_WITH_MONTH : MAX_EVENTS} />
        </div>
      </div>
    </div>
  );
}

/** The setup step: whoever opens the board picks what it shows, once. The choice lives in the URL. */
export function TimeframeSetup({ timeframes, onChoose }: { timeframes: readonly DisplayTimeframe[]; onChoose: (id: number | null) => void }) {
  const active = timeframes.find(t => t.isActive);
  return (
    <div className="hb-center hb-in hbd-setup">
      <h1 className="hb-heading">Which timeframe should this screen show?</h1>
      <p className="hb-lede">It stays on your choice until you change it from the settings button in the bottom-right corner.</p>
      <div className="hbd-setup-choices">
        <button className="hb-btn" onClick={() => onChoose(null)}>
          Always the active timeframe{active ? ` (now ${active.name})` : ''}
        </button>
        {timeframes.map(t => (
          <button key={t.id} className="hb-btn" onClick={() => onChoose(t.id)}>{t.name}</button>
        ))}
      </div>
    </div>
  );
}

/** No header band: every line goes to the boards. Only a lost connection shows, as a quiet corner mark. */
function StatusMark() {
  const { status } = useWall();
  if (status === 'live') return null;
  return <span className="hbd-mark" role="status">{status === 'offline' ? 'Reconnecting' : 'Paused'}</span>;
}

function PanelHead({ title, color }: { title: string; color?: string | null }) {
  const chip = chipColors(color);
  return (
    <h2 className="hbd-panel-head">
      {chip && <span className="hbd-swatch" style={{ background: chip.background }} aria-hidden="true" />}
      <span className="hbd-panel-title">{title}</span>
    </h2>
  );
}

function Rows({ rows, showGrade, featured = false }: { rows: DisplayRow[]; showGrade: boolean; featured?: boolean }) {
  return (
    <ol className="hbd-rows" data-featured={featured ? '' : undefined} data-grade={showGrade ? '' : undefined}>
      {rows.map((r, i) => (
        <li key={r.key} className="hbd-row hb-in" data-top={featured && r.rank <= 3 ? '' : undefined} style={{ '--i': i } as CSSProperties}>
          <span className="hbd-rank" data-rank-tier={displayRankTier(r.rank)}>{r.rank}</span>
          <span className="hbd-name">{r.name}</span>
          {showGrade && <span className="hbd-grade">{r.detail.replace(/^Grade /, 'Gr ')}</span>}
          <span className="hbd-pts">
            <span className="hbd-points">{formatPoints(r.points)}</span>
            <Gain row={r} />
          </span>
        </li>
      ))}
    </ol>
  );
}

/** This month's gains for a row: places climbed and points earned. Drops never reach the wall (D10a). */
function Gain({ row }: { row: DisplayRow }) {
  const rise = row.rankRise ?? 0;
  const gained = row.monthPoints ?? 0;
  if (rise <= 0 && gained <= 0) return null;
  return (
    <span className="hbd-gain">
      {rise > 0 && <span className="hbd-rise" title="Places climbed this month">▲{rise}</span>}
      {gained > 0 && <span className="hbd-gained" title="Points earned this month">+{formatPoints(gained)}</span>}
    </span>
  );
}

/** Overall leaders who climbed the most this month. A re-sort of the overall board; adds no one. */
function Climbers({ rows }: { rows: DisplayRow[] }) {
  return (
    <section className="hbd-panel hbd-climbers" aria-label="Biggest climbs this month">
      <PanelHead title="Biggest climbs this month" />
      <ol className="hbd-climb-list">
        {rows.map((r, i) => (
          <li key={r.key} className="hbd-row hb-in" style={{ '--i': i } as CSSProperties}>
            <span className="hbd-rank" data-rank-tier={displayRankTier(r.rank)}>{r.rank}</span>
            <span className="hbd-name">{r.name}</span>
            <span className="hbd-climb">▲{r.rankRise}</span>
          </li>
        ))}
      </ol>
    </section>
  );
}

function Band({ label, panels, showGrade }: { label: string; panels: WallPanel[]; showGrade: boolean }) {
  const cols = Math.min(panels.length, MAX_COLUMNS);
  const lines = panelLines(panels.length);
  // At five across, the grade gives its room to the name.
  const grade = showGrade && cols < MAX_COLUMNS;
  return (
    <section className="hbd-band" aria-label={label} style={{ flexGrow: lines } as CSSProperties}>
      <h2 className="hbd-band-label">{label}</h2>
      <div className="hbd-band-grid" style={{ '--cols': cols, '--lines': lines } as CSSProperties}>
        {panels.map(p => (
          <section key={p.id} className="hbd-panel" aria-label={p.title}>
            <PanelHead title={p.title} color={p.color} />
            <Rows rows={p.rows} showGrade={grade} />
          </section>
        ))}
      </div>
    </section>
  );
}

/** The rank colors, always beside their numerals (standing decision 5). Ranks above 10 never reach a wall. */
function RankKey() {
  const tiers: Array<[string, string]> = [['1', '1st'], ['2', '2nd'], ['3', '3rd'], ['4', '4th'], ['5', '5th'], ['top10', '6th–10th']];
  return (
    <div className="hbd-key" aria-label="Rank colors">
      {tiers.map(([tier, label]) => (
        <span key={tier} className="hbd-key-item"><span className="hbd-rank" data-rank-tier={tier} aria-hidden="true" />{label}</span>
      ))}
    </div>
  );
}

/** A friendly day for the coming week; later dates rely on the date block alone. */
function eventDay(iso: string, today: DateTime): string | null {
  const date = DateTime.fromISO(iso).startOf('day');
  const days = Math.round(date.diff(today, 'days').days);
  if (days <= 0) return 'Today';
  if (days === 1) return 'Tomorrow';
  if (days < 7) return date.toFormat('cccc');
  return null;
}

/** Upcoming events: metadata only (name, date, category, points available), soonest first. */
function Events({ events, categoryById, max }: { events: readonly DisplayEvent[]; categoryById: ReadonlyMap<number, { title: string; color: string | null }>; max: number }) {
  const today = DateTime.now().startOf('day');
  const shown = events.slice(0, max);
  const more = events.length - shown.length;
  return (
    <aside className="hbd-panel hbd-events" aria-label="Coming up">
      <PanelHead title="Coming up" />
      <p className="hbd-events-sub">Events where you can earn points</p>
      {shown.length ? (
        <ol className="hbd-event-list">
          {shown.map((e, i) => {
            const category = e.pointGroupId !== null ? categoryById.get(e.pointGroupId) : undefined;
            const date = DateTime.fromISO(e.date);
            const chip = chipColors(category?.color);
            return (
              <li key={e.key} className="hbd-event hb-in" style={{ '--i': i } as CSSProperties}>
                <span className="hbd-date"><b>{date.toFormat('d')}</b><span>{date.toFormat('LLL')}</span></span>
                <span className="hbd-event-body">
                  <span className="hbd-event-name">{e.name}</span>
                  <span className="hbd-event-meta">
                    {chip && <span className="hbd-swatch" style={{ background: chip.background }} aria-hidden="true" />}
                    <span className="hbd-event-meta-text">{[eventDay(e.date, today), category?.title ?? 'School event', `up to ${formatPoints(e.maxPoints)} pts`].filter(Boolean).join(' · ')}</span>
                  </span>
                </span>
              </li>
            );
          })}
        </ol>
      ) : <p className="hbd-empty">No upcoming events in this term yet. Keep an eye out for your next chance to earn points.</p>}
      {more > 0 && <p className="hbd-more">+{more} more coming up</p>}
    </aside>
  );
}
