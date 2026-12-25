import { useMemo, useState } from "react";
import { ChevronLeft, Copy, LockKeyhole } from "lucide-react";
import { Avatar, Change, Tabs, fmt } from "./Market";
import { fmtPrice, shortAddr, shortUsd } from "./lib/format";
import { PACE_DAYS, previewHolders, previewTrades, pumpPace, type PreviewCoin } from "./lib/previewCoins";

const FRAMES: Record<string, number> = { "15m": 900, "1H": 3600, "4H": 14400, "24H": 86400, ALL: Infinity };
const PREVIEW_BALANCE = 1_250_000;

function tok(n: number): string {
  if (n >= 1_000_000) return (n / 1_000_000).toLocaleString("en-US", { maximumFractionDigits: 2 }) + "M";
  if (n >= 1_000) return (n / 1_000).toLocaleString("en-US", { maximumFractionDigits: 1 }) + "K";
  return n.toLocaleString("en-US", { maximumFractionDigits: 0 });
}

function PriceChart({ coin, frame, mode }: { coin: PreviewCoin; frame: string; mode: "Line" | "Candles" }) {
  const [hover, setHover] = useState(-1);
  const pts = useMemo(() => {
    const now = Date.now() / 1000;
    const windowSec = FRAMES[frame] ?? 86400;
    const sliced = coin.history.filter((p) => now - p.t <= windowSec);
    const source = sliced.length > 1 ? sliced : coin.history.slice(-8);
    if (source.length <= 120) return source;
    const step = Math.ceil(source.length / 120);
    return source.filter((_, i) => i % step === 0 || i === source.length - 1);
  }, [coin, frame]);
  const w = 720;
  const h = 320;
  const left = 8;
  const right = 8;
  const top = 12;
  const plotBottom = 236;
  const volTop = 248;
  const volBottom = 292;
  const plotW = w - left - right;
  const values = pts.map((p) => p.p);
  const min = Math.min(...values);
  const max = Math.max(...values);
  const pad = (max - min) * 0.08 || max * 0.02 || 1e-12;
  const lo = min - pad;
  const hi = max + pad;
  const range = hi - lo || 1e-12;
  const x = (i: number) => left + (i * plotW) / Math.max(pts.length - 1, 1);
  const y = (v: number) => plotBottom - ((v - lo) / range) * (plotBottom - top);
  const line = values.map((v, i) => `${x(i)},${y(v)}`).join(" ");
  const up = values[values.length - 1] >= values[0];
  const color = up ? "#12874a" : "#c2410c";
  const vols = pts.map((p) => p.v ?? 0.4);
  const maxVol = Math.max(...vols, 0.01);
  const ticks = [0, 0.25, 0.5, 0.75, 1].map((f) => hi - f * range);
  const timeIdx = [0, Math.floor((pts.length - 1) / 2), pts.length - 1];
  const active = hover >= 0 ? pts[Math.min(hover, pts.length - 1)] : undefined;
  const candleW = Math.max(2.2, (plotW / pts.length) * 0.62);

  function pointFromEvent(e: { currentTarget: HTMLDivElement; clientX: number }) {
    const r = e.currentTarget.getBoundingClientRect();
    const ratio = (e.clientX - r.left) / r.width;
    const chartRatio = (ratio * w - left) / plotW;
    setHover(Math.max(0, Math.min(pts.length - 1, Math.round(chartRatio * (pts.length - 1)))));
  }

  return (
    <div
      className="previewPlot"
      onPointerLeave={() => setHover(-1)}
      onPointerMove={pointFromEvent}
      onPointerDown={pointFromEvent}
    >
      <svg viewBox={`0 0 ${w} ${h}`} preserveAspectRatio="none" role="img" aria-label={coin.symbol + " preview price chart"}>
        {ticks.map((price) => (
          <line key={price} x1={left} x2={left + plotW} y1={y(price)} y2={y(price)} stroke="rgba(10,14,12,0.08)" strokeDasharray="3 5" />
        ))}
        {pts.map((p, i) => {
          const bh = ((p.v ?? 0.4) / maxVol) * (volBottom - volTop);
          const prev = pts[Math.max(0, i - 1)].p;
          return (
            <rect
              key={p.t}
              x={x(i) - candleW / 2}
              y={volBottom - bh}
              width={candleW}
              height={bh}
              fill={p.p >= prev ? "rgba(18,135,74,0.28)" : "rgba(194,65,12,0.28)"}
            />
          );
        })}
        {mode === "Line" ? (
          <>
            <defs>
              <linearGradient id={"previewFill" + coin.symbol} x2="0" y2="1">
                <stop stopColor={color} stopOpacity=".18" />
                <stop offset="1" stopColor={color} stopOpacity="0" />
              </linearGradient>
            </defs>
            <polygon points={`${left},${plotBottom} ${line} ${left + plotW},${plotBottom}`} fill={`url(#previewFill${coin.symbol})`} />
            <polyline points={line} fill="none" stroke={color} strokeWidth="2" strokeLinejoin="round" strokeLinecap="round" vectorEffect="non-scaling-stroke" />
          </>
        ) : (
          pts.map((p, i) => {
            const open = pts[Math.max(0, i - 1)].p;
            const close = p.p;
            const high = Math.max(open, close) * 1.008;
            const low = Math.min(open, close) * 0.992;
            const rising = close >= open;
            const bodyTop = y(Math.max(open, close));
            const bodyBot = y(Math.min(open, close));
            return (
              <g key={p.t}>
                <line x1={x(i)} x2={x(i)} y1={y(high)} y2={y(low)} stroke={rising ? "#12874a" : "#c2410c"} strokeWidth="1.2" />
                <rect
                  x={x(i) - candleW / 2}
                  y={bodyTop}
                  width={candleW}
                  height={Math.max(1.4, bodyBot - bodyTop)}
                  fill={rising ? "#12874a" : "#c2410c"}
                />
              </g>
            );
          })
        )}
        {active && (
          <>
            <line x1={x(hover)} x2={x(hover)} y1={top} y2={volBottom} stroke="#8a908c" strokeDasharray="3 4" />
            <circle cx={x(hover)} cy={y(active.p)} r="3.5" fill={color} />
          </>
        )}
      </svg>
      <div className="chartPrices" aria-hidden="true">
        {ticks.map((price) => (
          <span key={price} style={{ top: `${(y(price) / h) * 100}%` }}>
            ${fmtPrice(price)}
          </span>
        ))}
      </div>
      <div className="chartTimes" aria-hidden="true">
        {timeIdx.map((i) => (
          <span key={pts[i].t}>{new Date(pts[i].t * 1000).toLocaleString([], { month: "short", day: "numeric", hour: "numeric" })}</span>
        ))}
      </div>
      {active && (
        <div className="previewTip">
          <b>${fmtPrice(active.p)}</b>
          <span>{new Date(active.t * 1000).toLocaleString()}</span>
        </div>
      )}
    </div>
  );
}

export function CoinDetail({ coin, ethUsd }: { coin: PreviewCoin; ethUsd: number }) {
  const [frame, setFrame] = useState("24H");
  const [chartMode, setChartMode] = useState<"Line" | "Candles">("Line");
  const [tab, setTab] = useState("Trades");
  const [side, setSide] = useState("Buy");
  const [amount, setAmount] = useState("");
  const [copied, setCopied] = useState(false);
  const buy = side === "Buy";
  const trades = useMemo(() => previewTrades(coin), [coin]);
  const holders = useMemo(() => previewHolders(coin), [coin]);
  const taxPct = coin.taxMode ? coin.creatorTaxBps / 100 : 0;
  const feePct = 1 + taxPct;
  const parsed = Number(amount);
  const valid = amount.trim() !== "" && Number.isFinite(parsed) && parsed > 0;
  const pace = pumpPace(PREVIEW_BALANCE);
  const PREVIEW_RESET = "18:42"; // example countdown for preview coins
  const priceEth = ethUsd > 0 ? coin.priceUsd / ethUsd : 0;
  const expected = !valid
    ? 0
    : buy
      ? priceEth > 0
        ? (parsed * (1 - feePct / 100)) / priceEth
        : 0
      : priceEth > 0
        ? parsed * priceEth * (1 - feePct / 100)
        : 0;
  const sellBlocked = !buy && valid && parsed > pace;

  async function copyAddress() {
    try {
      await navigator.clipboard.writeText(coin.address);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1400);
    } catch {
      setCopied(false);
    }
  }

  return (
    <div className="coinDetail">
      <a className="coinBack" href="#explore">
        <ChevronLeft size={16} />
        Explore
      </a>
      <div className="coinDetailHead">
        <div className="coinDetailIdentity">
          <Avatar c={coin} size={40} />
          <h1>
            {coin.name} <span className="muted">${coin.symbol}</span>
          </h1>
        </div>
        <div className="coinDetailMeta">
          <button type="button" className="previewAddr" onClick={copyAddress}>
            {shortAddr(coin.address)}
            <Copy size={13} />
            {copied ? "Copied" : "Copy"}
          </button>
          <span className="previewPill">Preview</span>
          <span className="capPill">Pump Pace · 30 days</span>
        </div>
      </div>

      <dl className="metricStrip">
        <div>
          <dt>Market Cap</dt>
          <dd>{shortUsd(coin.mcapUsd)}</dd>
        </div>
        <div>
          <dt>Liquidity</dt>
          <dd>100% Locked</dd>
        </div>
        <div>
          <dt>24h Volume</dt>
          <dd>{shortUsd(coin.vol24hUsd)}</dd>
        </div>
        <div>
          <dt>Holders</dt>
          <dd>{coin.holders}</dd>
        </div>
        <div>
          <dt>Pump Pace</dt>
          <dd>1/30 a day</dd>
        </div>
        <div>
          <dt>Creator Tax</dt>
          <dd>{taxPct ? taxPct + "%" : "0%"}</dd>
        </div>
      </dl>

      <div className="columns">
        <section className="panel stack chartCard">
          <div className="chartHead">
            <div>
              <h2 className="previewPrice">${fmtPrice(coin.priceUsd)}</h2>
              <p className="chartDelta">
                <Change c={coin} /> <span>24h</span>
                <span>MCap {shortUsd(coin.mcapUsd)}</span>
              </p>
            </div>
            <div className="chartTools">
              <Tabs items={["Line", "Candles"]} value={chartMode} on={(v) => setChartMode(v as "Line" | "Candles")} />
              <Tabs items={["15m", "1H", "4H", "24H", "ALL"]} value={frame} on={setFrame} />
            </div>
          </div>
          <PriceChart coin={coin} frame={frame} mode={chartMode} />
        </section>

        <section className="panel stack previewTrade">
          <Tabs
            items={["Buy", "Sell"]}
            value={side}
            on={(next) => {
              setSide(next);
              setAmount("");
            }}
          />
          <label>
            {buy ? "ETH amount" : coin.symbol + " amount"}
            <input
              inputMode="decimal"
              placeholder="0.00"
              value={amount}
              onChange={(e) => setAmount(e.target.value)}
              aria-label={buy ? "ETH amount" : coin.symbol + " amount"}
            />
          </label>
          <div className="previewPresets">
            {(buy ? ["0.05", "0.1", "0.25", "0.5"] : ["25%", "50%", "Max today"]).map((preset) => (
              <button
                type="button"
                key={preset}
                onClick={() => {
                  if (buy) setAmount(preset);
                  else if (preset === "25%") setAmount(String(PREVIEW_BALANCE * 0.25));
                  else if (preset === "50%") setAmount(String(PREVIEW_BALANCE * 0.5));
                  else setAmount(String(Math.floor(pace)));
                }}
              >
                {buy ? preset + " ETH" : preset}
              </button>
            ))}
          </div>
          <div className="previewQuote">
            <p>
              <span>Expected {buy ? coin.symbol : "ETH"}</span>
              <b>{valid && expected ? (buy ? tok(expected) + " " + coin.symbol : expected.toFixed(5) + " ETH") : "—"}</b>
            </p>
            <p>
              <span>Fee</span>
              <b>1% + {fmt(taxPct)}% tax</b>
            </p>
            <p>
              <span>Pump Pace</span>
              <b>1/30 of your bag per day</b>
            </p>
          </div>
          {!buy && (
            <p className="paceLine">
              You can sell <b>{tok(pace)}</b> today · resets in {PREVIEW_RESET} · out in {PACE_DAYS} days
            </p>
          )}
          {sellBlocked && <p className="previewWarn">That sell is over today's Pump Pace of {tok(pace)} {coin.symbol}.</p>}
          <small>Coins sent to you sell right away at the sender's pace. Preview balance: {tok(PREVIEW_BALANCE)} {coin.symbol}.</small>
          <button className="btn primary" type="button" disabled>
            Preview mode — launches soon
          </button>
        </section>
      </div>

      <section className="panel previewTables">
        <Tabs items={["Trades", "Holders", "Info"]} value={tab} on={setTab} />
        {tab === "Trades" && (
          <>
          <div className="previewStack">
            {trades.map((tx) => (
              <article className="tradeRow" key={tx.id}>
                <div>
                  <span className={"sideBadge " + (tx.side === "Buy" ? "buy" : "sell")}>{tx.side}</span>
                  <span>{shortAddr(tx.wallet)}</span>
                  <b>{tx.eth.toFixed(2)} ETH</b>
                </div>
                <p>
                  <span>
                    {tx.ago} · ${fmtPrice(tx.priceUsd)}
                  </span>
                  <span>
                    {tok(tx.tokens)} {coin.symbol}
                  </span>
                </p>
              </article>
            ))}
          </div>
          <div className="tableScroll">
            <table>
              <thead>
                <tr>
                  <th>Type</th>
                  <th>ETH</th>
                  <th>Tokens</th>
                  <th>Price</th>
                  <th>Wallet</th>
                  <th>Time</th>
                  <th>Tx</th>
                </tr>
              </thead>
              <tbody>
                {trades.map((tx) => (
                  <tr key={tx.id}>
                    <td>
                      <span className={"sideBadge " + (tx.side === "Buy" ? "buy" : "sell")}>{tx.side}</span>
                    </td>
                    <td>{tx.eth.toFixed(3)}</td>
                    <td>{tok(tx.tokens)}</td>
                    <td>${fmtPrice(tx.priceUsd)}</td>
                    <td>{shortAddr(tx.wallet)}</td>
                    <td>{tx.ago}</td>
                    <td>
                      <span className="previewTx">Preview</span>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          </>
        )}
        {tab === "Holders" && (
          <>
          <div className="previewStack">
            {holders.map((h) => (
              <article className="holderRow" key={h.rank}>
                <div>
                  <b>#{h.rank}</b>
                  <span>{shortAddr(h.address)}</span>
                  {h.label === "lp" && <span className="holderBadge">Locked LP</span>}
                  {h.label === "dev" && <span className="holderBadge">Dev</span>}
                  <strong>{h.sharePct.toFixed(2)}%</strong>
                </div>
                <i className="holderBar" style={{ width: Math.max(4, h.sharePct) + "%" }} />
                <p>
                  <span>
                    {tok(h.balance)} {coin.symbol}
                  </span>
                  <span>Can sell today {h.paceToday === null ? "—" : tok(h.paceToday)}</span>
                </p>
              </article>
            ))}
          </div>
          <div className="tableScroll">
            <table>
              <thead>
                <tr>
                  <th>Rank</th>
                  <th>Address</th>
                  <th>Balance</th>
                  <th>% of 1B</th>
                  <th>Can sell today</th>
                </tr>
              </thead>
              <tbody>
                {holders.map((h) => (
                  <tr key={h.rank}>
                    <td>{h.rank}</td>
                    <td>
                      {shortAddr(h.address)}
                      {h.label === "lp" && <span className="holderBadge">Locked LP</span>}
                      {h.label === "dev" && <span className="holderBadge">Dev</span>}
                    </td>
                    <td>{tok(h.balance)}</td>
                    <td>{h.sharePct.toFixed(2)}%</td>
                    <td>{h.paceToday === null ? "—" : tok(h.paceToday)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          </>
        )}
        {tab === "Info" && (
          <div className="previewAbout">
            <p>{coin.description}</p>
            <ul>
              <li>1 billion tokens. Liquidity stays locked in Uniswap v4.</li>
              <li>Pump Pace: everyone can sell 1/30 of their bag per day, so everyone is out in 30 days.</li>
              <li>Creator tax is {taxPct ? taxPct + "%" : "0%"}. The launchpad fee is 1%.</li>
              <li>You can always send tokens to another wallet. Sell speed moves with the coins, so splitting wallets doesn't help.</li>
              <li>This is preview data. It goes away when a real coin launches.</li>
            </ul>
            <p className="flex items-center gap-2">
              <LockKeyhole size={16} />
              Locked pool. Preview only.
            </p>
          </div>
        )}
      </section>
    </div>
  );
}

export function PreviewUnavailable({ live }: { live: boolean }) {
  return (
    <>
      <a className="external mb-5" href="#explore">
        <ChevronLeft size={16} />
        Explore coins
      </a>
      <div className="panel">
        {live
          ? "Live coins are up. Preview coins are gone."
          : "That preview coin isn't here."}
      </div>
    </>
  );
}
