import { useMemo, useState } from "react";
import { ChevronLeft, Copy, LockKeyhole } from "lucide-react";
import { Avatar, Change, Tabs, fmt } from "./Market";
import { fmtPrice, shortAddr, shortUsd } from "./lib/format";
import {
  previewHolders,
  previewTrades,
  sellCap,
  type PreviewCoin,
} from "./lib/previewCoins";

const FRAMES: Record<string, number> = { "15m": 900, "1H": 3600, "4H": 14400, "24H": 86400, ALL: Infinity };
const PREVIEW_BALANCE = 1_250_000;

function tok(n: number): string {
  if (n >= 1_000_000) return (n / 1_000_000).toLocaleString("en-US", { maximumFractionDigits: 2 }) + "M";
  if (n >= 1_000) return (n / 1_000).toLocaleString("en-US", { maximumFractionDigits: 1 }) + "K";
  return n.toLocaleString("en-US", { maximumFractionDigits: 0 });
}

function PriceChart({ coin, frame }: { coin: PreviewCoin; frame: string }) {
  const [hover, setHover] = useState(-1);
  const pts = useMemo(() => {
    const now = Date.now() / 1000;
    const windowSec = FRAMES[frame] ?? 86400;
    const sliced = coin.history.filter((p) => now - p.t <= windowSec);
    return sliced.length > 1 ? sliced : coin.history.slice(-2);
  }, [coin, frame]);
  const w = 720;
  const h = 280;
  const values = pts.map((p) => p.p);
  const min = Math.min(...values);
  const max = Math.max(...values);
  const range = max - min || max * 0.02 || 1e-12;
  const x = (i: number) => (i * w) / (pts.length - 1);
  const y = (v: number) => h - 18 - ((v - min) / range) * (h - 36);
  const line = values.map((v, i) => `${x(i)},${y(v)}`).join(" ");
  const up = values[values.length - 1] >= values[0];
  const color = up ? "#12874a" : "#c2410c";
  const active = hover >= 0 ? pts[Math.min(hover, pts.length - 1)] : undefined;
  return (
    <div
      className="previewPlot"
      onPointerLeave={() => setHover(-1)}
      onPointerMove={(e) => {
        const r = e.currentTarget.getBoundingClientRect();
        setHover(Math.max(0, Math.min(pts.length - 1, Math.round(((e.clientX - r.left) / r.width) * (pts.length - 1)))));
      }}
    >
      <svg viewBox={`0 0 ${w} ${h}`} preserveAspectRatio="none" role="img" aria-label={coin.symbol + " preview price chart"}>
        <defs>
          <linearGradient id={"previewFill" + coin.symbol} x2="0" y2="1">
            <stop stopColor={color} stopOpacity=".22" />
            <stop offset="1" stopColor={color} stopOpacity="0" />
          </linearGradient>
        </defs>
        <polygon points={`0,${h} ${line} ${w},${h}`} fill={`url(#previewFill${coin.symbol})`} />
        <polyline points={line} fill="none" stroke={color} strokeWidth="2.2" strokeLinejoin="round" vectorEffect="non-scaling-stroke" />
        {active && (
          <>
            <line x1={x(hover)} x2={x(hover)} y1="0" y2={h} stroke="#8a908c" strokeDasharray="4 4" />
            <circle cx={x(hover)} cy={y(active.p)} r="4" fill={color} />
          </>
        )}
      </svg>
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
  const [tab, setTab] = useState("Transactions");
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
  const cap = sellCap(PREVIEW_BALANCE);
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
  const sellBlocked = !buy && valid && parsed > cap;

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
      <a className="external mb-5" href="#explore">
        <ChevronLeft size={16} />
        Explore coins
      </a>
      <div className="previewBanner" role="note">
        Preview data — example market only. This is not live mainnet liquidity.
      </div>
      <header className="coinDetailHead">
        <div className="identity">
          <Avatar c={coin} size={58} />
          <div>
            <h1>
              {coin.name} <span className="muted">${coin.symbol}</span>
            </h1>
            <div className="coinDetailMeta">
              <button type="button" className="previewAddr" onClick={copyAddress}>
                {shortAddr(coin.address)}
                <Copy size={13} />
                {copied ? "Copied" : "Copy"}
              </button>
              <span className="previewPill">Preview data</span>
              <span className="capPill">10% / 200k cap</span>
            </div>
          </div>
        </div>
        <dl className="coinDetailStats">
          <div>
            <dt>Market cap</dt>
            <dd>{shortUsd(coin.mcapUsd)}</dd>
          </div>
          <div>
            <dt>Price</dt>
            <dd>${fmtPrice(coin.priceUsd)}</dd>
          </div>
          <div>
            <dt>24h</dt>
            <dd>
              <Change c={coin} />
            </dd>
          </div>
          <div>
            <dt>Liquidity</dt>
            <dd>100% locked Uniswap v4</dd>
          </div>
          <div>
            <dt>24h volume</dt>
            <dd>{shortUsd(coin.vol24hUsd)}</dd>
          </div>
          <div>
            <dt>Holders</dt>
            <dd>{coin.holders}</dd>
          </div>
        </dl>
      </header>

      <div className="columns">
        <section className="panel stack">
          <div className="between flex-wrap">
            <div>
              <h2 className="previewPrice">${fmtPrice(coin.priceUsd)}</h2>
              <Change c={coin} /> <small>24h preview</small>
            </div>
            <Tabs items={["15m", "1H", "4H", "24H", "ALL"]} value={frame} on={setFrame} />
          </div>
          <PriceChart coin={coin} frame={frame} />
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
            {(buy ? ["0.05", "0.1", "0.25", "0.5"] : ["25%", "50%", "10% Cap"]).map((preset) => (
              <button
                type="button"
                key={preset}
                onClick={() => {
                  if (buy) setAmount(preset);
                  else if (preset === "25%") setAmount(String(PREVIEW_BALANCE * 0.25));
                  else if (preset === "50%") setAmount(String(PREVIEW_BALANCE * 0.5));
                  else setAmount(String(cap));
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
              <span>Launchpad fee + creator tax</span>
              <b>1% + {fmt(taxPct)}%</b>
            </p>
            <p>
              <span>Daily sell cap</span>
              <b>min(10% eligible, 200,000)</b>
            </p>
            <p>
              <span>Preview sell cap left</span>
              <b>{tok(cap)} {coin.symbol}</b>
            </p>
          </div>
          {sellBlocked && <p className="previewWarn">This preview sell is above the daily cap of {tok(cap)} {coin.symbol}.</p>}
          <small>Tokens received by wallet transfer unlock for selling after 48h. Preview balance: {tok(PREVIEW_BALANCE)} {coin.symbol}.</small>
          <button className="btn primary" type="button" disabled>
            Preview mode — Mainnet contracts not deployed yet
          </button>
        </section>
      </div>

      <section className="panel previewTables">
        <Tabs items={["Transactions", "Holders", "About"]} value={tab} on={setTab} />
        {tab === "Transactions" && (
          <>
          <div className="previewStack">
            {trades.map((tx) => (
              <article key={tx.id}>
                <div>
                  <span className={"sideBadge " + (tx.side === "Buy" ? "buy" : "sell")}>{tx.side}</span>
                  <b>{tx.eth.toFixed(3)} ETH</b>
                </div>
                <p>{tok(tx.tokens)} {coin.symbol} · ${fmtPrice(tx.priceUsd)}</p>
                <small>{shortAddr(tx.wallet)} · {tx.ago} · Preview tx</small>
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
              <article key={h.rank}>
                <div>
                  <b>#{h.rank}</b>
                  <span>{shortAddr(h.address)}</span>
                  {h.label === "lp" && <span className="holderBadge">Uniswap v4 Pool · Locked 100%</span>}
                  {h.label === "dev" && <span className="holderBadge">Dev</span>}
                </div>
                <p>{tok(h.balance)} · {h.sharePct.toFixed(2)}% of 1B</p>
                <small>24h sell cap left: {h.sellCapRemaining === null ? "Locked" : tok(h.sellCapRemaining)}</small>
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
                  <th>24h sell cap left</th>
                </tr>
              </thead>
              <tbody>
                {holders.map((h) => (
                  <tr key={h.rank}>
                    <td>{h.rank}</td>
                    <td>
                      {shortAddr(h.address)}
                      {h.label === "lp" && <span className="holderBadge">Uniswap v4 Pool · Locked 100%</span>}
                      {h.label === "dev" && <span className="holderBadge">Dev</span>}
                    </td>
                    <td>{tok(h.balance)}</td>
                    <td>{h.sharePct.toFixed(2)}%</td>
                    <td>{h.sellCapRemaining === null ? "Locked" : tok(h.sellCapRemaining)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          </>
        )}
        {tab === "About" && (
          <div className="previewAbout">
            <p>{coin.description}</p>
            <ul>
              <li>Supply is fixed at 1 billion tokens. Liquidity is 100% locked in Uniswap v4.</li>
              <li>Each wallet can sell at most the lesser of 10% of its eligible balance or 200,000 tokens per rolling 24 hours.</li>
              <li>Creator tax on this preview coin is {taxPct ? taxPct + "%" : "none"}. The launchpad fee is 1%.</li>
              <li>Wallet-to-wallet transfers are not blocked. Transferred tokens unlock for selling after 48 hours.</li>
              <li>These figures are preview data and disappear automatically once a real mainnet coin is launched.</li>
            </ul>
            <p className="flex items-center gap-2">
              <LockKeyhole size={16} />
              Locked LP · Uniswap v4 · Preview only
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
          ? "Preview coins are hidden because live launches are now on Explore."
          : "This preview coin is not available."}
      </div>
    </>
  );
}
