import { useState, useEffect, useRef, type ReactNode } from "react";
import {
  Wallet,
  ArrowUpRight,
  Copy,
  X,
  ChevronLeft,
  LockKeyhole,
} from "lucide-react";
import {
  Home,
  Mark,
  coins,
  Avatar,
  Graph,
  Change,
  Clock,
  fmt,
  Tabs,
  type Coin,
} from "./Market";

const address = "0x742de31938f7Db5B4d6c1B10e6D342ac980D35B2";
function Stat({ title, children }: { title: string; children: ReactNode }) {
  return (
    <div className="between stat">
      <span>{title}</span>
      <b>{children}</b>
    </div>
  );
}
function Address({ value }: { value: string }) {
  const [done, set] = useState(false);
  return (
    <button
      className="flex items-center gap-2 muted"
      onClick={async () => {
        try {
          await navigator.clipboard.writeText(value);
          set(true);
          setTimeout(() => set(false), 2000);
        } catch {
          prompt("Copy address", value);
        }
      }}
    >
      {done ? "Copied" : value.slice(0, 6) + "…" + value.slice(-4)}
      <Copy size={14} />
    </button>
  );
}
const back = (
  <a className="external mb-5" href="#explore">
    <ChevronLeft size={16} />
    Explore coins
  </a>
);
type Actions = {
  connected: boolean;
  connect: () => void;
  rules: () => void;
  notice: (message: string) => void;
};
function Token({
  c,
  connected,
  connect,
  rules,
  notice,
}: Actions & { c: Coin }) {
  const [period, frame] = useState("1D"),
    [mode, setMode] = useState("Price"),
    [side, setSide] = useState("Buy"),
    [amount, update] = useState(""),
    [slip, tolerance] = useState("3%");
  const buy = side === "Buy",
    market = mode === "Market cap",
    n = +amount,
    output =
      n * (1 - (1 + c.tax) / 100) * (buy ? 2500 / c.price : c.price / 2500),
    unit = buy ? " " + c.t : " ETH",
    display = (v: number) => (buy ? fmt(v) : v.toFixed(8)) + unit,
    left = c.limit - c.sold;
  const error =
    n < 0
      ? "Enter a positive amount."
      : buy && n > 3.84
        ? "Insufficient ETH balance."
        : !buy && n > left
          ? "Exceeds your daily allowance of " + fmt(left) + " " + c.t + "."
          : "";
  return (
    <>
      {back}
      <div className="between mb-7 flex-wrap">
        <div className="identity">
          <Avatar c={c} size={58} />
          <div>
            <h1>
              {c.name} <span className="muted">${c.t}</span>
            </h1>
            <Address value={c.ca} />
          </div>
        </div>
        <div className="flex flex-wrap gap-3">
          <a className="btn" href="https://gmgn.ai/" target="_blank">
            Trade on GMGN <ArrowUpRight size={16} />
          </a>
          <a className="btn" href="https://blockscout.com/" target="_blank">
            Blockscout <ArrowUpRight size={16} />
          </a>
        </div>
      </div>
      <div className="columns">
        <div className="panel stack">
          <div className="between flex-wrap">
            <div>
              <h1>${market ? fmt(c.cap) : c.price.toFixed(9)}</h1>
              <Change c={c} /> <small>24h</small>
            </div>
            <Tabs items={["Price", "Market cap"]} value={mode} on={setMode} />
          </div>
          <Graph c={c} period={period} market={market} />
          <Tabs
            items={["15M", "1H", "4H", "1D", "ALL"]}
            value={period}
            on={frame}
          />
          <hr />
          <Stat title="Market cap">${fmt(c.cap)}</Stat>
          <Stat title="24h volume">${fmt(c.vol)}</Stat>
          <Stat title="Supply">1 billion</Stat>
          <Stat title="Creator tax">
            {c.tax
              ? c.tax + "% · " + (c.tax === 2 ? "Auto-Burn" : "Creator ETH")
              : "None"}
          </Stat>
          <p className="flex items-center gap-2">
            <LockKeyhole size={16} /> Locked LP · Uniswap v4 · Ownerless
          </p>
        </div>
        <div className="stack">
          <section className="panel stack">
            <Tabs
              items={["Buy", "Sell"]}
              value={side}
              on={(s) => {
                setSide(s);
                update("");
              }}
            />
            <label>
              {side} amount · {buy ? "ETH" : c.t}
              <input
                type="number"
                step="any"
                min="0"
                placeholder="0.00"
                value={amount}
                onChange={(e) => update(e.target.value)}
              />
            </label>
            <Stat title="Estimated output">{display(output)}</Stat>
            <small>Slippage tolerance</small>
            <Tabs
              items={["1%", "3%", "5%", "10%"]}
              value={slip}
              on={tolerance}
            />
            <Stat title="Minimum output">
              {display(output * (1 - parseInt(slip) / 100))}
            </Stat>
            <Stat title="Swap fee incl. tax">{1 + c.tax}%</Stat>
            {error && <p className="text-orange-400">{error}</p>}
            <button
              className="btn primary"
              disabled={connected && (!n || !!error)}
              onClick={() =>
                connected
                  ? notice("Swap preview complete. No transaction sent.")
                  : connect()
              }
            >
              {connected ? side + " " + c.t : "Connect wallet"}
            </button>
          </section>
          <section className="panel stack">
            <h2>Your daily sell gauge</h2>
            <Stat title="Sold in this window">
              {fmt(c.sold)} / {fmt(c.limit)}
            </Stat>
            <progress value={c.sold} max={c.limit || 1} />
            <Stat title="Total balance">
              {fmt(c.balance)} {c.t}
            </Stat>
            <Stat title="Eligible to sell">{fmt(c.balance - c.pending)}</Stat>
            <Stat title="Locked · 24h transfer-in">{fmt(c.pending)}</Stat>
            <Stat title="Remaining today">
              <span className="accent">{fmt(left)}</span>
            </Stat>
            <Stat title="Window resets in">
              <Clock sell />
            </Stat>
            <button className="muted" onClick={rules}>
              How daily limits work ↗
            </button>
          </section>
        </div>
      </div>
    </>
  );
}
function Launch({ connected, connect, rules, notice }: Actions) {
  const [name, setName] = useState(""),
    [t, setT] = useState(""),
    [url, setUrl] = useState(""),
    [dev, setDev] = useState("0"),
    [tax, setTax] = useState(0),
    [dest, setDest] = useState("Creator ETH"),
    [preset, setPreset] = useState("0 ETH");
  const rate = 2500 * (1 - (1 + tax) / 100),
    net = Math.max(+dev, 0) * rate,
    fraction = net / (4500 + net);
  return (
    <>
      {back}
      <h1>Launch a coin</h1>
      <p className="mt-2 mb-7">
        One billion tokens. $4,500 starting market cap. Permanently locked
        liquidity.
      </p>
      <form
        className="columns"
        onSubmit={(e) => {
          e.preventDefault();
          if (!name.trim()) return notice("Enter a token name.");
          notice("Launch preview complete. No transaction sent.");
        }}
      >
        <section className="stack panel">
          <h2>Token details</h2>
          <div className="grid grid-cols-2 gap-4">
            <label>
              Token name
              <input
                value={name}
                required
                maxLength={32}
                placeholder="Hood Dog"
                onChange={(e) => setName(e.target.value)}
              />
            </label>
            <label>
              Ticker
              <input
                required
                value={t}
                pattern="[a-zA-Z0-9]+"
                maxLength={10}
                placeholder="HOOD"
                onChange={(e) => setT(e.target.value.toUpperCase())}
              />
            </label>
          </div>
          <label>
            Image / metadata URL
            <input
              type="url"
              required
              pattern="https?://.+"
              placeholder="https://…"
              value={url}
              onChange={(e) => setUrl(e.target.value)}
            />
          </label>
          <hr />
          <h2>
            Atomic dev buy <small>Optional</small>
          </h2>
          <label>
            Amount in ETH
            <input
              type="number"
              required
              min="0"
              max="3.8388"
              step="any"
              value={dev}
              onChange={(e) => {
                setDev(e.target.value);
                setPreset("");
              }}
            />
          </label>
          <Tabs
            items={["0 ETH", "~5%", "~10%"]}
            value={preset}
            on={(s) => {
              setPreset(s);
              const f = parseInt(s.replace("~", "")) / 100;
              setDev(((4500 * f) / (1 - f) / rate).toFixed(6));
            }}
          />
          <b className="accent">
            ≈ {fmt(Math.round(fraction * 1e9))} tokens ·{" "}
            {(100 * fraction).toFixed(2)}% of supply
          </b>
          <p>
            No free creator tokens. You buy with ETH in the launch transaction,
            under the same daily sell limits.
          </p>
          <hr />
          <div className="between">
            <h2>
              Creator tax <small>Immutable</small>
            </h2>
            <b className="accent">{tax}%</b>
          </div>
          <input
            type="range"
            aria-label="Creator tax"
            value={tax}
            min="0"
            max="5"
            step="0.1"
            onChange={(e) => {
              setTax(+e.target.value);
              setPreset("");
            }}
          />
          <label>
            Destination
            <select
              value={tax ? dest : "None"}
              onChange={(e) => {
                const d = e.target.value;
                setTax(d === "None" ? 0 : tax || 1);
                if (d !== "None") setDest(d);
                setPreset("");
              }}
            >
              <option>None</option>
              <option>Creator ETH</option>
              <option>Auto-Burn for Holders</option>
            </select>
          </label>
        </section>
        <aside className="stack">
          <section className="stack panel">
            <small>Live preview</small>
            <div className="identity">
              <div className="relative">
                <Avatar c={coins[4]} size={60} />
                {/^https?:\/\//.test(url) && (
                  <img
                    key={url}
                    className="absolute inset-0 w-full h-full object-cover rounded-full"
                    referrerPolicy="no-referrer"
                    alt=""
                    src={url}
                    onError={(e) => (e.currentTarget.hidden = true)}
                  />
                )}
              </div>
              <div className="min-w-0 break-all">
                <h2>{name || "Token name"}</h2>
                <p>${t || "TICKER"}</p>
              </div>
            </div>
            <small>Locked LP · Uniswap v4</small>
          </section>
          <section className="stack panel">
            <h2>Launch summary</h2>
            <Stat title="Launch fee · Chainlink">$3 / 0.0012 ETH</Stat>
            <Stat title="Dev buy">{+dev} ETH</Stat>
            <Stat title="Post-launch swap fee">{fmt(1 + tax)}%</Stat>
            <hr />
            <Stat title="Total before gas">
              {(+dev + 0.0012).toFixed(6)} ETH
            </Stat>
            {connected ? (
              <button className="btn primary" type="submit">
                Preview launch
              </button>
            ) : (
              <button className="btn primary" type="button" onClick={connect}>
                Connect wallet
              </button>
            )}
            <small>
              Robinhood Chain Mainnet · Chain ID 4663
              <br />
              Gas paid in ETH. Estimates use sample pricing.
            </small>
            <button type="button" className="muted" onClick={rules}>
              Review PPP rules ↗
            </button>
          </section>
        </aside>
      </form>
    </>
  );
}
function Dashboard({
  tab,
  connected,
  connect,
  notice,
}: Actions & { tab: string }) {
  const [claimed, claim] = useState(sessionStorage.pppClaim === "yes"),
    held = coins.filter((c) => c.balance),
    hold = tab === "Holdings",
    fees = tab === "Creator fees";
  if (!connected)
    return (
      <section className="panel stack max-w-xl mx-auto my-16 text-center">
        <h1>{fees ? tab : "Wallet profile"}</h1>
        <p>Connect a preview wallet to view balances and creator fees.</p>
        <button className="btn primary" onClick={connect}>
          Connect wallet
        </button>
      </section>
    );
  return (
    <div className="stack">
      <div className="between flex-wrap">
        <h1>Wallet profile</h1>
        <Address value={address} />
      </div>
      <div className="panel between flex-wrap">
        {[
          [
            "Portfolio value",
            "$" + fmt(held.reduce((s, c) => s + c.balance * c.price, 9600)),
          ],
          ["Robinhood Chain", "3.84 ETH"],
          ["Coins held", "4"],
          ["Coins launched", "2"],
          ["Creator fees earned", "1.824 ETH"],
        ].map(([title, v]) => (
          <div key={title}>
            <small>{title}</small>
            <h2>{v}</h2>
          </div>
        ))}
      </div>
      <div>
        <Tabs
          items={["Holdings", "Coins launched", "Creator fees"]}
          value={tab}
          on={(s) =>
            (location.hash =
              s === "Creator fees"
                ? "fees"
                : s === "Holdings"
                  ? "profile"
                  : "profile/launched")
          }
        />
      </div>
      {fees ? (
        <section className="panel stack">
          <h2>Creator fees</h2>
          <small>Claimable in PPPFeeVault</small>
          <h1 className="accent">{claimed ? "0" : "0.428"} ETH</h1>
          <p>
            1.824 ETH earned across 2 launches · {claimed ? "1.824" : "1.396"}{" "}
            ETH claimed
          </p>
          <button
            className="btn primary justify-self-start"
            disabled={claimed}
            onClick={() => {
              claim(true);
              sessionStorage.pppClaim = "yes";
              notice("Preview fees claimed. No transaction sent.");
            }}
          >
            {claimed ? "Claimed" : "Claim creator fees"}
          </button>
        </section>
      ) : (
        <div className="panel overflow-auto">
          <table>
            <thead>
              <tr>
                {(hold
                  ? [
                      "Token",
                      "24h chart",
                      "Balance",
                      "Value",
                      "24h",
                      "Left today",
                      "",
                    ]
                  : ["Token", "Market cap", "24h volume", "Creator tax", ""]
                ).map((s) => (
                  <th key={s}>{s}</th>
                ))}
              </tr>
            </thead>
            <tbody>
              {(hold ? held : [coins[0], coins[5]]).map((c) => (
                <tr key={c.t}>
                  <td>
                    <a className="identity" href={"#token/" + c.t}>
                      <Avatar c={c} size={36} />${c.t}
                    </a>
                  </td>
                  {hold ? (
                    <>
                      <td>
                        <Graph c={c} />
                      </td>
                      <td>{fmt(c.balance)}</td>
                      <td>${fmt(c.balance * c.price)}</td>
                      <td>
                        <Change c={c} />
                      </td>
                      <td>
                        {fmt(c.limit - c.sold)} / {fmt(c.limit)}
                      </td>
                    </>
                  ) : (
                    <>
                      <td>${fmt(c.cap)}</td>
                      <td>${fmt(c.vol)}</td>
                      <td>{c.tax}%</td>
                    </>
                  )}
                  <td>
                    <a className="accent" href={"#token/" + c.t}>
                      {hold ? "Trade" : "View"} ↗
                    </a>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
function Rules() {
  return (
    <>
      <h2>24h Community Pump</h2>
      <p>
        Every 24 hours, the team picks one coin based on real trading volume and
        community support on X. The pot buys it on Uniswap v4 and burns the
        tokens. The pot cannot be withdrawn as ETH.
      </p>
      <Stat title="Last winner">$PEPE · 8.42 ETH</Stat>
      <Stat title="Total $PPP burned">48,291,604 PPP</Stat>
      <hr />
      <h2>One standard launch</h2>
      <p>
        $3 in ETH at the Chainlink rate. Each coin starts at a $4,500 market cap
        on Uniswap v4 with one billion fixed tokens and 100% permanently locked
        liquidity. No owner, minting or bonding curve. Creators get no free
        tokens, but can buy at launch under the same limits.
      </p>
      <h2>Built-in DCA out</h2>
      <p>
        Each wallet can sell the lesser of 5% of eligible balance or 200,000
        tokens per rolling 24 hours. Unused allowance never rolls over. Wallets
        holding 1,000 tokens or fewer may exit their entire eligible balance.
        Transfers are free; incoming transfers unlock for selling after 24
        hours.
      </p>
      <h2>Where fees go</h2>
      <p>
        Each swap pays 1% in ETH, plus an optional fixed 0–5% creator tax for
        creator ETH or auto-burn. PPPFeeVault divides the 1% between the
        treasury (50%), $PPP buy and burn (30%), and the Community Pump (20%).
      </p>
      <small>Locked liquidity prevents LP removal, not trading losses.</small>
    </>
  );
}
export default function App() {
  const [hash, route] = useState(location.hash),
    [connected, set] = useState(false),
    [msg, say] = useState(""),
    [modal, open] = useState("");
  const dialog = useRef<HTMLDialogElement>(null),
    timer = useRef(0);
  useEffect(() => {
    const change = () => {
      route(location.hash);
      window.scrollTo(0, 0);
    };
    window.addEventListener("hashchange", change);
    return () => window.removeEventListener("hashchange", change);
  }, []);
  const [page = "explore", key] = hash.slice(1).split("/"),
    active = !page || page === "token" ? "explore" : page;
  function notice(message: string) {
    say(message);
    clearTimeout(timer.current);
    timer.current = window.setTimeout(() => say(""), 3200);
  }
  function show(type: string) {
    open(type);
    dialog.current?.showModal();
    dialog.current?.scrollTo(0, 0);
  }
  const actions = {
    connected,
    connect: () => show("Wallet"),
    rules: () => show("How PPP works"),
    notice,
  };
  return (
    <>
      <header>
        <div className="wrap nav">
          <a href="#explore" className="brand">
            <Mark />
            PPP
          </a>
          <nav>
            {[
              ["explore", "Explore"],
              ["launch", "Launch"],
              ...(connected ? [["profile", "Profile"]] : []),
              ["fees", "Creator fees"],
            ].map(([k, v]) => (
              <a
                key={k}
                href={"#" + k}
                className={active === k ? "active" : ""}
              >
                {v}
              </a>
            ))}
          </nav>
          <span className="network" title="Mainnet · Chain ID 4663">
            <i />
            Robinhood Chain
          </span>
          <button className="btn primary wallet" onClick={actions.connect}>
            <Wallet size={17} />
            {connected ? "0x742d…35B2" : "Connect wallet"}
          </button>
        </div>
      </header>
      <main className="wrap">
        {page === "launch" ? (
          <Launch {...actions} />
        ) : page === "token" ? (
          <Token
            key={key}
            c={coins.find((c) => c.t === key) || coins[0]}
            {...actions}
          />
        ) : page === "profile" || page === "fees" ? (
          <Dashboard
            tab={
              page === "fees"
                ? "Creator fees"
                : key
                  ? "Coins launched"
                  : "Holdings"
            }
            {...actions}
          />
        ) : (
          <Home rules={actions.rules} />
        )}
      </main>
      <footer className="wrap between flex-wrap">
        <span>
          PPP · Player Pump Player &nbsp; / &nbsp; Robinhood Chain · 4663 · ETH
          · Uniswap v4
        </span>
        <span>
          Preview · Sample data only. Locked LP doesn’t prevent losses.
        </span>
        <button onClick={actions.rules}>How PPP works ↗</button>
      </footer>
      <dialog
        ref={dialog}
        onClick={(e) => {
          if (e.target === dialog.current) dialog.current.close();
        }}
      >
        <div className="stack panel">
          <div className="between">
            <h1>{modal}</h1>
            <button aria-label="Close" onClick={() => dialog.current?.close()}>
              <X />
            </button>
          </div>
          {modal === "Wallet" ? (
            <>
              {connected ? (
                <Address value={address} />
              ) : (
                <h2>Connect a preview wallet</h2>
              )}
              <p>
                This preview uses sample balances on Robinhood Chain. No real
                wallet is linked and no transactions are sent.
              </p>
              <button
                className="btn primary"
                onClick={() => {
                  set(!connected);
                  dialog.current?.close();
                  notice(
                    connected
                      ? "Wallet disconnected"
                      : "Preview wallet connected",
                  );
                }}
              >
                {connected ? "Disconnect wallet" : "Connect preview wallet"}
              </button>
            </>
          ) : (
            <Rules />
          )}
        </div>
      </dialog>
      {msg && (
        <div className="toast" role="status">
          {msg}
        </div>
      )}
    </>
  );
}
