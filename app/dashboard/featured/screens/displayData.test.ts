import { describe, expect, it, vi } from 'vitest';
import type { DisplayBoard, DisplayBoards } from '@/app/supaApi/universal/displayTypes';
import { buildSlides, buildStandingsWall, parseTimeframeSetting, toDisplayRows } from './displayData';

const board = (key: string, title: string, count: number, color: string | null = null): DisplayBoard => ({
  key, title, color,
  rows: Array.from({ length: count }, (_, i) => ({ key: `${key}:${i}`, rank: i + 1, firstName: `First${i}`, lastName: 'Example', grade: 9, totalPoints: (count - i) * 10, monthPoints: null, rankRise: null })),
});
const empty: DisplayBoards = { timeframes: [], timeframeId: 1, overall: board('overall', 'Overall', 0), grades: [], pointGroups: [], monthGain: board('month', 'Most points this month', 0), upcomingEvents: [] };

describe('TV display rotation', () => {
  it('keeps a usable empty screen when nothing is published', () => {
    expect(buildSlides(empty)).toEqual([expect.objectContaining({ id: 'empty', rows: [] })]);
  });

  it('renders each board as its own slide, in server order, without adding or dropping rows', () => {
    const data: DisplayBoards = { ...empty, overall: board('overall', 'Overall', 10), pointGroups: [board('pg-1', 'Service', 3, '#fff')], grades: [board('grade-9', 'Grade 9', 2)] };
    const slides = buildSlides(data);
    expect(slides.map(s => [s.id, s.rows.length])).toEqual([['overall', 10], ['pg-1', 3], ['grade-9', 2]]);
    expect(slides[1].title).toBe('Service');
    expect(slides[2].title).toBe('Grade 9 standouts');
  });

  it('carries only the opaque key, name, grade, points and rank', () => {
    const [row] = toDisplayRows(board('overall', 'Overall', 1));
    expect(row).toEqual({ key: 'overall:0', name: 'First0 Example', detail: 'Grade 9', points: 10, rank: 1, monthPoints: null, rankRise: null });
  });

  it('keeps tied ranks as the server sent them', () => {
    const tied: DisplayBoard = { key: 'overall', title: 'Overall', color: null, rows: [
      { key: 'overall:0', rank: 1, firstName: 'A', lastName: 'A', grade: 9, totalPoints: 50, monthPoints: null, rankRise: null },
      { key: 'overall:1', rank: 1, firstName: 'B', lastName: 'B', grade: 9, totalPoints: 50, monthPoints: null, rankRise: null },
      { key: 'overall:2', rank: 3, firstName: 'C', lastName: 'C', grade: 9, totalPoints: 40, monthPoints: null, rankRise: null },
    ] };
    expect(toDisplayRows(tied).map(r => r.rank)).toEqual([1, 1, 3]);
  });
});

describe('whole-school board', () => {
  it('puts every board on one page, each panel exactly one board in server order', () => {
    const data: DisplayBoards = {
      ...empty,
      overall: board('overall', 'Overall', 10),
      pointGroups: [board('pg-2', 'Effort', 4, '#1565C0'), board('pg-1', 'Kindness', 2, '#2E7D32')],
      grades: [board('grade-9', 'Grade 9', 3), board('grade-10', 'Grade 10', 1)],
    };
    const wall = buildStandingsWall(data);
    expect(wall.overall).toHaveLength(10);
    expect(wall.categories.map(p => [p.id, p.title, p.color, p.rows.length])).toEqual([['pg-2', 'Effort', '#1565C0', 4], ['pg-1', 'Kindness', '#2E7D32', 2]]);
    expect(wall.grades.map(p => [p.id, p.rows.length])).toEqual([['grade-9', 3], ['grade-10', 1]]);
    expect(wall.categories[0].rows[0]).toEqual({ key: 'pg-2:0', name: 'First0 Example', detail: 'Grade 9', points: 40, rank: 1, monthPoints: null, rankRise: null });
  });

  it('drops a row ranked above 10 and a panel left with no rows', () => {
    const errors = vi.spyOn(console, 'error').mockImplementation(() => {});
    const leaked = board('grade-9', 'Grade 9', 1);
    const data: DisplayBoards = { ...empty, overall: board('overall', 'Overall', 11), grades: [{ ...leaked, rows: [{ ...leaked.rows[0], rank: 11 }] }] };
    const wall = buildStandingsWall(data);
    expect(wall.overall.map(r => r.rank)).toEqual([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
    expect(wall.grades).toEqual([]);
    expect(errors).toHaveBeenCalled();
    errors.mockRestore();
  });

  it('labels events with their ranked category and passes events through untouched', () => {
    const events = [
      { key: 'e1', name: 'Food drive', date: '2026-12-08', maxPoints: 20, pointGroupId: 1 },
      { key: 'e2', name: 'Assembly', date: '2026-12-09', maxPoints: 5, pointGroupId: 3 },
    ];
    const wall = buildStandingsWall({ ...empty, pointGroups: [board('pg-1', 'Kindness', 1, '#2E7D32')], upcomingEvents: events });
    expect(wall.events).toBe(events);
    expect(wall.categoryById.get(1)).toEqual({ title: 'Kindness', color: '#2E7D32' });
    expect(wall.categoryById.has(3)).toBe(false);
  });
});

describe('monthly gains on the whole-school board', () => {
  it('passes 30-day points and climbs through, and lists overall climbers biggest first', () => {
    const overall = board('overall', 'Overall', 4);
    const rows = overall.rows.map((r, i) => ({ ...r, monthPoints: [30, null, 12, 5][i], rankRise: [null, 6, 2, 6][i] }));
    const wall = buildStandingsWall({ ...empty, overall: { ...overall, rows } });
    expect(wall.overall.map(r => [r.monthPoints, r.rankRise])).toEqual([[30, null], [null, 6], [12, 2], [5, 6]]);
    expect(wall.climbers.map(r => [r.rank, r.rankRise])).toEqual([[2, 6], [4, 6], [3, 2]]);
  });

  it('shows at most five climbers and no climbers panel data for a quiet month', () => {
    const overall = board('overall', 'Overall', 8);
    const rows = overall.rows.map((r, i) => ({ ...r, rankRise: i + 1 }));
    expect(buildStandingsWall({ ...empty, overall: { ...overall, rows } }).climbers.map(r => r.rankRise)).toEqual([8, 7, 6, 5, 4]);
    expect(buildStandingsWall({ ...empty, overall }).climbers).toEqual([]);
  });

  it('gives the month board its own panel, or none when it is empty', () => {
    expect(buildStandingsWall(empty).monthGain).toBeNull();
    const wall = buildStandingsWall({ ...empty, monthGain: board('month', 'Most points this month', 3) });
    expect(wall.monthGain?.rows.map(r => r.points)).toEqual([30, 20, 10]);
  });
});

describe('whole-school board timeframe setting', () => {
  it('reads active, a pinned id, or not chosen yet', () => {
    expect(parseTimeframeSetting('active')).toEqual({ kind: 'active' });
    expect(parseTimeframeSetting('12')).toEqual({ kind: 'pinned', id: 12 });
    for (const raw of [null, '', 'abc', '-1', '1.5', 'Active']) expect(parseTimeframeSetting(raw)).toEqual({ kind: 'unset' });
  });
});
