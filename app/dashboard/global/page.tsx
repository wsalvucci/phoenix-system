"use client";
import { StandingsWall } from "@/components/display/StandingsWall";

/** The whole-school board: overall, every point category, every grade and upcoming events on one static page. */
export default function GlobalDashboard() {
  return <StandingsWall queryName="global-display" />;
}
