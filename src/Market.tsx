import { useState, useEffect, type ReactNode } from "react";
import {
  Clock3,
  Plus,
  Search,
  LayoutGrid,
  List,
  Star,
  Flame,
  ChartNoAxesColumn,
  LockKeyhole,
  ArrowUpRight,
  CircleHelp,
  ChevronRight,
} from "lucide-react";
import type { Coin, Point } from "./lib/data";
import { useVault } from "./lib/data";
import { GMGN_HOME } from "./lib/contracts";
import { ageLabel, fmtEth, fmtPrice, hms, imageSrc, shortUsd, toNum } from "./lib/format";

export type { Coin } from "./lib/data";
export const fmt = (n: number) => n.toLocaleString("en-US", { maximumFractionDigits: 2 });

export function Avatar({ c, size = 46 }: { c: Pick<Coin, "metadataURI" | "symbol" | "address">; size?: number }) {
  const src = imageSrc(c.metadataURI);
  const [failed, setFailed] = useState(false);
  const flagship = c.symbol?.toUpperCase() === "PPP";
  return (
    <span className="avatar" style={{ width: size, height: size, backgroundImage: "none", position: "relative", overflow: "hidden" }}>
      {flagship || !src || failed ? (
        flagship ? (
          <img src="/ppp-logo.png" alt="PPP" style={{ width: "100%", height: "100%", objectFit: "contain" }} />
        ) : (
          <b style={{ fontSize: Math.max(11, size / 3.2) }}>{(c.symbol || "?").slice(0, 3)}</b>
        )
      ) : (
        <img
          src={src}
          alt=""
          referrerPolicy="no-referrer"
          onError={() => setFailed(true)}
          style={{ position: "absolute", inset: 0, width: "100%", height: "100%", objectFit: "cover", borderRadius: "inherit" }}
        />
      )}
    </span>
  );
}

/** Live countdown to a unix timestamp (seconds). Shows "—" when unknown. */
export function Countdown({ to }: { to?: number }) {
  const [now, set] = useState(Date.now());
  useEffect(() => {
    const id = setInterval(() => set(Date.now()), 1000);
    return () => clearInterval(id);
  }, []);
  if (!to) return <time>—</time>;
  return <time>{hms(to - now / 1000)}</time>;
}

export function Tabs({
  items,
  value,
  on,
  icons = [],
}: {
  items: string[];
  value: string;
  on: (s: string) => void;
  icons?: ReactNode[];
}) {
  return (
    <div className="tabs">
      {items.map((s, i) => (
        <button type="button" key={s} aria-pressed={s === value} onClick={() => on(s)}>
          {icons[i]}
          {s}
        </button>
      ))}
    </div>
  );
}

export function Change({ c }: { c: Pick<Coin, "change24h"> }) {
  const ch = c.change24h;
  return (
    <span className={"change " + (ch < 0 ? "down" : "")}>
      <ArrowUpRight size={16} strokeWidth={2.5} />
      {ch > 0 ? "+" : ""}
      {ch}%
    </span>
  );
}

const PERIOD_SEC: Record<string, number> = { "15M": 900, "1H": 3600, "4H": 14400, "1D": 86400, ALL: Infinity };

/** Real price chart from Uniswap v4 Swap events (PoolManager logs). */
export function Graph({
  c,
  period = "",
  market = false,
}: {
  c: Pick<Coin, "history" | "priceUsd" | "change24h" | "address">;
  period?: string;
  market?: boolean;
}) {
  const [hover, set] = useState(-1);
  const now = Date.now() / 1000;
  const windowSec = period ? PERIOD_SEC[period] ?? 86400 : 86400;
  let pts: Point[] = c.history.filter((p) => p.t === 0 || now - p.t <= windowSec);
  if (!pts.length) pts = [{ t: 0, p: c.priceUsd }];
  if (pts.length === 1) pts = [pts[0], { t: now, p: c.priceUsd || pts[0].p }];
  else pts = [...pts, { t: now, p: c.priceUsd || pts[pts.length - 1].p }];
  const n = pts.length,
    w = period ? 680 : 140,
    h = period ? 260 : 70;
  const values = pts.map((p) => p.p);
  const min = Math.min(...values),
    max = Math.max(...values);
  const range = max - min || Math.max(max * 0.02, 1e-18);
  const y = (v: number) => h - 6 - ((v - min) / range) * (h - 13);
  const points = values.map((v, i) => `${(i * w) / (n - 1)},${y(v)}`).join(" ");
  const up = values[n - 1] >= values[0];
  const color = !up ? "#ff633b" : "var(--green)";
  const id = "fill" + c.address.slice(2, 12) + (period ? "p" : "s");
  const hv = hover >= 0 ? pts[Math.min(hover, n - 1)] : undefined;
  return (
    <div
      className={period ? "plot" : "spark"}
      onPointerLeave={() => set(-1)}
      onPointerMove={(e) => {
        if (period) {
          const r = e.currentTarget.getBoundingClientRect();
          set(Math.max(0, Math.min(n - 1, Math.round(((e.clientX - r.left) / r.width) * (n - 1)))));
        }
      }}
    >
      <svg viewBox={`0 0 ${w} ${h}`} preserveAspectRatio="none">
        <defs>
          <linearGradient id={id} x2="0" y2="1">
            <stop stopColor={color} stopOpacity=".24" />
            <stop offset="1" stopColor={color} stopOpacity="0" />
          </linearGradient>
        </defs>
        <polygon points={`0,${h} ${points} ${w},${h}`} fill={`url(#${id})`} />
        <polyline
          points={points}
          fill="none"
          stroke={color}
          strokeWidth={period ? 2 : 1.7}
          strokeLinejoin="round"
          vectorEffect="non-scaling-stroke"
        />
        {hover >= 0 && (
          <line x1={(hover * w) / (n - 1)} x2={(hover * w) / (n - 1)} y2={h} stroke="#999" strokeDasharray="4" />
        )}
      </svg>
      {hv && (
        <small className="tooltip">
          {market ? shortUsd(hv.p * 1e9) : "$" + fmtPrice(hv.p)} ·{" "}
          {hv.t ? new Date(hv.t * 1000).toLocaleString() : "now"}
        </small>
      )}
    </div>
  );
}

const PUMP_WINDOW_SEC = 24 * 60 * 60;
const DIAL_R = 132;
const DIAL_C = 2 * Math.PI * DIAL_R;

function PumpDial({ nextPump }: { nextPump?: number }) {
  const [now, setNow] = useState(Date.now());
  useEffect(() => {
    const id = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(id);
  }, []);
  const remaining = nextPump ? Math.max(0, nextPump - now / 1000) : undefined;
  const progress = remaining === undefined ? 0 : Math.min(1, Math.max(0, 1 - remaining / PUMP_WINDOW_SEC));
  const ticks = Array.from({ length: 60 }, (_, i) => {
    const a = (i / 60) * Math.PI * 2 - Math.PI / 2;
    const major = i % 5 === 0;
    const inner = major ? 148 : 154;
    const outer = 164;
    return {
      x1: 180 + Math.cos(a) * inner,
      y1: 180 + Math.sin(a) * inner,
      x2: 180 + Math.cos(a) * outer,
      y2: 180 + Math.sin(a) * outer,
      major,
    };
  });
  const tip = progress * Math.PI * 2 - Math.PI / 2;
  return (
    <div className="pumpDial" aria-hidden="true">
      <svg viewBox="0 0 360 360">
        <defs>
          <radialGradient id="pumpGlow" cx="50%" cy="50%" r="50%">
            <stop offset="0%" stopColor="#CCFF00" stopOpacity="0.2" />
            <stop offset="48%" stopColor="#CCFF00" stopOpacity="0.05" />
            <stop offset="100%" stopColor="#CCFF00" stopOpacity="0" />
          </radialGradient>
          <pattern id="pumpDots" width="10" height="10" patternUnits="userSpaceOnUse">
            <circle cx="1.1" cy="1.1" r="0.7" fill="#CCFF00" fillOpacity="0.16" />
          </pattern>
          <radialGradient id="pumpDotFade" cx="50%" cy="50%" r="50%">
            <stop offset="0%" stopColor="#fff" stopOpacity="0.9" />
            <stop offset="62%" stopColor="#fff" stopOpacity="0.35" />
            <stop offset="100%" stopColor="#fff" stopOpacity="0" />
          </radialGradient>
          <mask id="pumpDotMask">
            <rect width="360" height="360" fill="url(#pumpDotFade)" />
          </mask>
        </defs>
        <circle cx="180" cy="180" r="168" fill="url(#pumpGlow)" />
        <circle cx="180" cy="180" r="168" fill="url(#pumpDots)" mask="url(#pumpDotMask)" />
        <circle cx="180" cy="180" r="164" fill="none" stroke="#2a2d28" strokeWidth="1" />
        <circle cx="180" cy="180" r="142" fill="none" stroke="#232622" strokeWidth="1" />
        <circle cx="180" cy="180" r="118" fill="none" stroke="#1d201c" strokeWidth="1" />
        <circle cx="180" cy="180" r="96" fill="none" stroke="#CCFF00" strokeOpacity="0.18" strokeWidth="1" />
        {ticks.map((t, i) => (
          <line
            key={i}
            x1={t.x1}
            y1={t.y1}
            x2={t.x2}
            y2={t.y2}
            stroke={t.major ? "#CCFF00" : "#3a3e38"}
            strokeOpacity={t.major ? 0.55 : 0.7}
            strokeWidth={t.major ? 1.4 : 1}
          />
        ))}
        <circle
          cx="180"
          cy="180"
          r={DIAL_R}
          fill="none"
          stroke="#1a1c19"
          strokeWidth="3.5"
        />
        <circle
          className="pumpArc"
          cx="180"
          cy="180"
          r={DIAL_R}
          fill="none"
          stroke="#CCFF00"
          strokeWidth="3.5"
          strokeLinecap="round"
          strokeDasharray={DIAL_C}
          strokeDashoffset={DIAL_C * (1 - progress)}
          transform="rotate(-90 180 180)"
        />
        {remaining !== undefined && (
          <circle
            className="pumpDialPulse"
            cx={180 + Math.cos(tip) * DIAL_R}
            cy={180 + Math.sin(tip) * DIAL_R}
            r="4.2"
            fill="#CCFF00"
          />
        )}
      </svg>
      <img src="/ppp-logo.png" alt="" />
    </div>
  );
}

export function Home({
  rules,
  coins,
  ethUsd,
  loading,
  error,
}: {
  rules: () => void;
  coins: Coin[];
  ethUsd: number;
  loading: boolean;
  error?: string;
}) {
  const [sort, sortBy] = useState("Trending"),
    [q, search] = useState(""),
    [list, setList] = useState(false),
    [stars, save] = useState<string[]>(() => {
      try {
        return JSON.parse(localStorage.pppStars || "[]");
      } catch {
        return [];
      }
    });
  const vault = useVault();
  const pot = vault.data?.dailyPumpPot;
  const nextPump = vault.data ? Number(vault.data.nextPumpTime) : 0;
  const key = (c: Coin) => c.address.toLowerCase();
  const shown = coins
    .filter(
      (c) =>
        (sort !== "Watchlist" || stars.includes(key(c))) &&
        `${c.name} $${c.symbol} ${c.address}`.toLowerCase().includes(q.toLowerCase().trim()),
    )
    .sort((a, b) =>
      sort === "Newest"
        ? Number(b.blockNumber - a.blockNumber)
        : sort === "Volume"
          ? b.vol24hUsd - a.vol24hUsd
          : b.vol24hUsd - a.vol24hUsd || b.mcapUsd - a.mcapUsd,
    );
  return (
    <>
      <section className="hero">
        <div className="heroCopy">
          <div className="pumpKicker">
            <i />
            24H COMMUNITY PUMP
          </div>
          <div className="amount">
            {pot !== undefined ? fmtEth(pot, 4) + " ETH" : "— ETH"}{" "}
            <span>{pot !== undefined && ethUsd ? "≈ $" + fmt(toNum(pot) * ethUsd) : ""}</span>
          </div>
          <button className="timer" onClick={rules} title="Time until next community pump">
            <Clock3 size={15} />
            <Countdown to={nextPump || undefined} />
          </button>
          <p>The 20% fee pool is hand-picked daily for the strongest organic community.</p>
          <div className="heroActions">
            <a className="btn primary" href="#launch">
              <Plus size={19} />
              Launch a coin
            </a>
            <button className="btn" onClick={rules}>
              <CircleHelp size={17} />
              How it works
            </button>
          </div>
          <div className="pumpMeta">
            <span>20% of swap fees</span>
            <span>Hand-picked daily</span>
            <span>Buy and burn</span>
          </div>
        </div>
        <PumpDial nextPump={nextPump || undefined} />
      </section>
      <div className="heading">
        <h1>Explore coins</h1>
        <div className="tools">
          <label className="search">
            <Search size={18} />
            <input
              type="search"
              placeholder="Search coins or address"
              aria-label="Search coins or address"
              value={q}
              onChange={(e) => search(e.target.value)}
            />
          </label>
          <div className="views">
            {[<LayoutGrid key="g" />, <List key="l" />].map((icon, i) => (
              <button
                key={i}
                title={i ? "List view" : "Grid view"}
                aria-pressed={list === !!i}
                onClick={() => setList(!!i)}
              >
                {icon}
              </button>
            ))}
          </div>
        </div>
      </div>
      <div className="filters">
        <Tabs
          items={["Trending", "Newest", "Volume", "Watchlist"]}
          icons={[<Flame key="f" />, <Clock3 key="c" />, <ChartNoAxesColumn key="v" />, <Star key="s" />]}
          value={sort}
          on={sortBy}
        />
        <a className="external" target="_blank" rel="noreferrer" href={GMGN_HOME}>
          Trade on GMGN <ArrowUpRight size={17} />
        </a>
      </div>
      <div className={list ? "cards listing" : "cards"}>
        {shown.map((c) => {
          const star = stars.includes(key(c));
          return (
            <article className="coin" key={c.address}>
              <div className="identity">
                <Avatar c={c} />
                <div className="min-w-0">
                  <a className="coinlink" href={"#token/" + c.address}>
                    {c.name}
                  </a>
                  <small>
                    ${c.symbol} <i>·</i> {ageLabel(c.launchedAt)}
                  </small>
                </div>
              </div>
              <button
                className={"star " + (star ? "accent" : "")}
                aria-pressed={star}
                title={star ? "Remove from watchlist" : "Add to watchlist"}
                onClick={() => {
                  const next = star ? stars.filter((t) => t !== key(c)) : [...stars, key(c)];
                  save(next);
                  localStorage.pppStars = JSON.stringify(next);
                }}
              >
                <Star size={18} fill={star ? "currentColor" : "none"} />
              </button>
              <div className="mid">
                <div>
                  <small>Market cap</small>
                  <strong>{shortUsd(c.mcapUsd)}</strong>
                  <Change c={c} />
                </div>
                <Graph c={c} />
              </div>
              <div className="coinFoot">
                <span>
                  24h vol <b>{shortUsd(c.vol24hUsd)}</b>
                </span>
                <span>
                  <LockKeyhole size={13} />
                  Locked LP
                </span>
              </div>
            </article>
          );
        })}
      </div>
      {!shown.length && (
        <div className="panel text-center">
          {loading
            ? "Loading coins from Robinhood Chain…"
            : error
              ? "Could not load coins: " + error
              : q
                ? "No matching coins."
                : sort === "Watchlist"
                  ? "Star a coin to add it to your watchlist."
                  : "No coins launched yet. Be the first to launch one."}
          <button
            className="accent mx-auto mt-4 flex"
            onClick={() => {
              search("");
              sortBy("Trending");
            }}
          >
            View trending <ChevronRight size={18} />
          </button>
        </div>
      )}
    </>
  );
}
