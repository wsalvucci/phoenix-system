import { describe, expect, it, vi } from 'vitest';
import type { DisplayBoard, DisplayBoards } from '@/app/supaApi/universal/displayTypes';
import { buildSlides, buildStandingsWall, toDisplayRows } from './displayData';

const board = (key: string, title: string, count: number, color: string | null = null): DisplayBoard => ({
  key, title, color,
  rows: Array.from({ length: count }, (_, i) => ({ key: `${key}:${i}`, rank: i + 1, firstName: `First${i}`, lastName: 'Example', grade: 9, totalPoints: (count - i) * 10 })),
});
const empty: DisplayBoards = { timeframes: [], timeframeId: 1, overall: board('overall', 'Overall', 0), grades: [], pointGroups: [], upcomingEvents: [] };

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
    expect(row).toEqual({ key: 'overall:0', name: 'First0 Example', detail: 'Grade 9', points: 10, rank: 1 });
  });

  it('keeps tied ranks as the server sent them', () => {
    const tied: DisplayBoard = { key: 'overall', title: 'Overall', color: null, rows: [
      { key: 'overall:0', rank: 1, firstName: 'A', lastName: 'A', grade: 9, totalPoints: 50 },
      { key: 'overall:1', rank: 1, firstName: 'B', lastName: 'B', grade: 9, totalPoints: 50 },
      { key: 'overall:2', rank: 3, firstName: 'C', lastName: 'C', grade: 9, totalPoints: 40 },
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
    expect(wall.categories[0].rows[0]).toEqual({ key: 'pg-2:0', name: 'First0 Example', detail: 'Grade 9', points: 40, rank: 1 });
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
