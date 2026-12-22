import { useState, useEffect, type ReactNode } from "react";
import {
  Trophy,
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
import { GMGN_HOME, IS_CONFIGURED } from "./lib/contracts";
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

export function SetupBanner() {
  if (IS_CONFIGURED) return null;
  return (
    <div className="panel stack mb-7" role="status">
      <h2 className="accent">Mainnet contracts pending deployment</h2>
      <p>
        The PPP contracts are not configured for this site yet. After running <code>DeployMainnet.s.sol</code> on Robinhood
        Chain Mainnet (4663), set <code>VITE_PPP_FACTORY_ADDRESS</code>, <code>VITE_PPP_HOOK_ADDRESS</code> and{" "}
        <code>VITE_PPP_FEE_VAULT_ADDRESS</code> in <code>.env</code> at the repository root and rebuild. Until then, live data is empty
        and all transactions are disabled.
      </p>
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
      <SetupBanner />
      <section className="hero">
        <div className="heroArt" />
        <div className="relative">
          <div className="flex items-center gap-3">
            <Trophy className="accent" size={24} />
            <h2>24h Community Pump</h2>
            <button className="timer" onClick={rules} title="Time until next community pump">
              <Clock3 size={15} />
              <Countdown to={nextPump || undefined} />
            </button>
          </div>
          <div className="amount">
            {pot !== undefined ? fmtEth(pot, 4) + " ETH" : "— ETH"}{" "}
            <span>{pot !== undefined && ethUsd ? "≈ $" + fmt(toNum(pot) * ethUsd) : IS_CONFIGURED ? "" : "Pending deployment"}</span>
          </div>
          <p>Every 24 hours, one hand-picked community coin gets bought and burned.</p>
          <div className="flex gap-3 mt-7">
            <a className="btn primary" href="#launch">
              <Plus size={19} />
              Launch a coin
            </a>
            <button className="btn" onClick={rules}>
              <CircleHelp size={17} />
              How it works
            </button>
          </div>
        </div>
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
          {!IS_CONFIGURED
            ? "No coins yet — mainnet contracts pending deployment."
            : loading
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
