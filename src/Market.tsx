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

const rows: [
  string,
  string,
  number,
  number,
  number,
  number,
  number,
  number,
  number?,
  number?,
  number?,
][] = [
  [
    "Hood Dog",
    "HOOD",
    2480000,
    846200,
    128.46,
    1,
    185,
    0,
    4820000,
    120000,
    320000,
  ],
  [
    "Pepe Chain",
    "PEPE",
    1840000,
    512380,
    86.24,
    0,
    93,
    1,
    1050000,
    12500,
    50000,
  ],
  ["Moon Cat", "MCAT", 972400, 384690, 64.82, 2, 42, 2, 900],
  [
    "Lil Pengo",
    "PENG",
    764300,
    295620,
    42.17,
    0,
    420,
    3,
    3850000,
    60000,
    50000,
  ],
  ["Player Pump Player", "PPP", 5480000, 935700, 34.78, 0, 1470, -1],
  ["Shiba Rider", "RIDE", 387000, 145800, -12.3, 3, 615, 4],
  ["Giga Frog", "GIGA", 123500, 76500, 24.89, 1, 18, 5],
  ["Night Cat", "NIGHT", 62400, 24780, 17.5, 0, 8, 6],
];
export const coins = rows.map(
  (
    [
      name,
      t,
      cap,
      vol,
      change,
      tax,
      age,
      art,
      balance = 0,
      sold = 0,
      pending = 0,
    ],
    i,
  ) => ({
    name,
    t,
    cap,
    vol,
    change,
    tax,
    age,
    art,
    balance,
    sold,
    pending,
    i,
    price: cap / 1e9,
    ca: "0xaf63c9d42785fe21bd56c3a276e9ab71de0f" + (1463 + i),
    limit:
      balance <= 1000
        ? balance - pending
        : Math.min((balance - pending) * 0.05, 200000),
  }),
);
export type Coin = (typeof coins)[number];
export const fmt = (n: number) =>
    n.toLocaleString("en-US", { maximumFractionDigits: 2 }),
  short = (n: number) =>
    "$" + (n >= 1e6 ? (n / 1e6).toFixed(2) + "M" : (n / 1000).toFixed(1) + "K");
export function Mark() {
  return (
    <svg width="40" viewBox="0 0 52 40" fill="currentColor">
      <path
        fillRule="evenodd"
        d="M0 38 12 2h8L8 38zm12 0L24 2h8L20 38zm12 0L36 2h5c18 0 11 24-3 24h-2l-4 12zm15-27-2 7c6 0 8-7 2-7"
      />
    </svg>
  );
}
export function Avatar({ c, size = 46 }: { c: Coin; size?: number }) {
  return (
    <span
      className="avatar"
      style={{
        width: size,
        height: size,
        backgroundImage: c.art < 0 ? "none" : "url(/avatars.jpg)",
        backgroundPosition: `${(c.art % 3) * 50}% ${Math.floor(c.art / 3) * 50}%`,
      }}
    >
      {c.art < 0 && <Mark />}
    </span>
  );
}
export function Clock({ sell = false }) {
  const [now, set] = useState(Date.now());
  useEffect(() => {
    const id = setInterval(() => set(Date.now()), 1000);
    return () => clearInterval(id);
  }, []);
  let s = 86400 - ((Math.floor(now / 1000) + (sell ? 19232 : 0)) % 86400);
  return (
    <time>
      {[Math.floor(s / 3600), Math.floor(s / 60) % 60, s % 60]
        .map((n) => String(n).padStart(2, "0"))
        .join(":")}
    </time>
  );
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
        <button
          type="button"
          key={s}
          aria-pressed={s === value}
          onClick={() => on(s)}
        >
          {icons[i]}
          {s}
        </button>
      ))}
    </div>
  );
}
export function Change({ c }: { c: Coin }) {
  return (
    <span className={"change " + (c.change < 0 ? "down" : "")}>
      <ArrowUpRight size={16} strokeWidth={2.5} />
      {c.change > 0 ? "+" : ""}
      {c.change}%
    </span>
  );
}
export function Graph({
  c,
  period = "",
  market = false,
}: {
  c: Coin;
  period?: string;
  market?: boolean;
}) {
  const [hover, set] = useState(-1);
  let seed =
    1087 + c.i * 777 + (period.charCodeAt(0) || 0) * 371 + period.length * 15;
  const rand = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
  const n = period ? 260 : 76,
    w = period ? 680 : 140,
    h = period ? 260 : 70;
  let walk = 0;
  const raw = Array.from({ length: n }, () => (walk += rand() - 0.5));
  const values = raw.map((a, i) => {
    const x = i / (n - 1);
    return (
      (c.change < 0 ? -1 : 1) * x +
      ((a - raw[n - 1] * x) * 1.62) / Math.sqrt(n) +
      Math.sin(x * 18 + c.i) * 0.065 * Math.sin(Math.PI * x)
    );
  });
  const min = Math.min(...values),
    range = Math.max(...values) - min;
  const y = (v: number) => h - 6 - ((v - min) / range) * (h - 13),
    points = values.map((v, i) => `${(i * w) / (n - 1)},${y(v)}`).join(" "),
    color = c.change < 0 ? "#ff633b" : "var(--green)",
    id = "fill" + c.t;
  const duration =
    (
      { "15M": 15, "1H": 60, "4H": 240, "1D": 1440, ALL: 10080 } as Record<
        string,
        number
      >
    )[period] || 1440;
  const price =
    c.price *
    Math.max(
      0.01,
      1 +
        (((values[hover] - values[n - 1]) * Math.abs(c.change)) /
          (100 + c.change)) *
          Math.min(1.1, Math.sqrt(duration / 1440)),
    );
  return (
    <div
      className={period ? "plot" : "spark"}
      onPointerLeave={() => set(-1)}
      onPointerMove={(e) => {
        if (period) {
          const r = e.currentTarget.getBoundingClientRect();
          set(
            Math.max(
              0,
              Math.min(
                n - 1,
                Math.round(((e.clientX - r.left) / r.width) * (n - 1)),
              ),
            ),
          );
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
          <line
            x1={(hover * w) / (n - 1)}
            x2={(hover * w) / (n - 1)}
            y2={h}
            stroke="#999"
            strokeDasharray="4"
          />
        )}
      </svg>
      {hover >= 0 && (
        <small className="tooltip">
          ${market ? fmt(price * 1e9) : price.toFixed(9)} ·{" "}
          {new Date(
            Date.now() - duration * 60000 * (1 - hover / (n - 1)),
          ).toLocaleString()}
        </small>
      )}
    </div>
  );
}
export function Home({ rules }: { rules: () => void }) {
  const [sort, sortBy] = useState("Trending"),
    [q, search] = useState(""),
    [list, setList] = useState(false),
    [stars, save] = useState<string[]>(() =>
      JSON.parse(localStorage.pppStars || "[]"),
    );
  const shown = coins
    .filter(
      (c) =>
        (sort !== "Watchlist" || stars.includes(c.t)) &&
        `${c.name} $${c.t} ${c.ca}`
          .toLowerCase()
          .includes(q.toLowerCase().trim()),
    )
    .sort((a, b) =>
      sort === "Newest"
        ? a.age - b.age
        : sort === "Volume"
          ? b.vol - a.vol
          : a.i - b.i,
    );
  return (
    <>
      <section className="hero">
        <div className="heroArt" />
        <div className="relative">
          <div className="flex items-center gap-3">
            <Trophy className="accent" size={24} />
            <h2>24h Community Pump</h2>
            <button
              className="timer"
              onClick={rules}
              title="Time until next community pump"
            >
              <Clock3 size={15} />
              <Clock />
            </button>
          </div>
          <div className="amount">
            12.846 ETH <span>≈ $32,115.00</span>
          </div>
          <p>One community coin gets bought and burned every 24 hours.</p>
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
            {[<LayoutGrid />, <List />].map((icon, i) => (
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
          icons={[<Flame />, <Clock3 />, <ChartNoAxesColumn />, <Star />]}
          value={sort}
          on={sortBy}
        />
        <a className="external" target="_blank" href="https://gmgn.ai/">
          Trade on GMGN <ArrowUpRight size={17} />
        </a>
      </div>
      <div className={list ? "cards listing" : "cards"}>
        {shown.map((c) => {
          const star = stars.includes(c.t);
          return (
            <article className="coin" key={c.t}>
              <div className="identity">
                <Avatar c={c} />
                <div className="min-w-0">
                  <a className="coinlink" href={"#token/" + c.t}>
                    {c.name}
                  </a>
                  <small>
                    ${c.t} <i>·</i>{" "}
                    {c.age < 60
                      ? c.age + "m"
                      : c.age < 1440
                        ? Math.floor(c.age / 60) + "h"
                        : "1d"}{" "}
                    ago
                  </small>
                </div>
              </div>
              <button
                className={"star " + (star ? "accent" : "")}
                aria-pressed={star}
                title={star ? "Remove from watchlist" : "Add to watchlist"}
                onClick={() => {
                  const next = star
                    ? stars.filter((t) => t !== c.t)
                    : [...stars, c.t];
                  save(next);
                  localStorage.pppStars = JSON.stringify(next);
                }}
              >
                <Star size={18} fill={star ? "currentColor" : "none"} />
              </button>
              <div className="mid">
                <div>
                  <small>Market cap</small>
                  <strong>{short(c.cap)}</strong>
                  <Change c={c} />
                </div>
                <Graph c={c} />
              </div>
              <div className="coinFoot">
                <span>
                  24h vol <b>{short(c.vol)}</b>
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
          {q
            ? "No matching coins."
            : "Star a coin to add it to your watchlist."}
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
