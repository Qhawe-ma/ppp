import { useState, useEffect, useLayoutEffect, useRef, useMemo, type ReactNode } from "react";
import {
  Wallet,
  ArrowUpRight,
  Copy,
  X,
  ChevronLeft,
  LockKeyhole,
  ExternalLink,
  Compass,
  Plus,
  UserRound,
  BookOpen,
  ImagePlus,
  ChevronDown,
} from "lucide-react";
import {
  useAccount,
  useBalance,
  useChainId,
  useConnect,
  usePublicClient,
  useSwitchChain,
  useWalletClient,
} from "wagmi";
import { formatUnits, isAddress, parseEventLogs, type Address, type Hex } from "viem";
import { Home, Avatar, Graph, Change, Tabs, fmt, type Coin } from "./Market";
import { CoinDetail, PreviewUnavailable } from "./Coin";
import { previewCoin } from "./lib/previewCoins";
import { PumpPaceExplainer } from "./PumpPaceExplainer";
import { useCoins, useLaunchFee, useSellStatus, useVault } from "./lib/data";
import { useWalletAuth } from "./lib/walletContext";
import Admin from "./Admin";
import {
  FACTORY_ADDRESS,
  FEE_VAULT_ADDRESS,
  HOOK_ADDRESS,
  IS_CONFIGURED,
  PERMIT2,
  QUOTER,
  UNIVERSAL_ROUTER,
  erc20Abi,
  factoryAbi,
  feeVaultAbi,
  permit2Abi,
  quoterAbi,
  universalRouterAbi,
  explorerAddress,
  explorerTx,
} from "./lib/contracts";
import { buildV4ExactInSwap } from "./lib/swap";
import {
  ageLabel,
  errMsg,
  fmtEth,
  fmtPrice,
  fmtTok,
  imageSrc,
  parseAmount,
  shortAddr,
  shortUsd,
  taxModeLabel,
  toNum,
} from "./lib/format";

// HH:MM until the PPP Exit window resets (24h after the first sell).
function ResetHM({ to }: { to: number }) {
  const [now, setNow] = useState(Date.now());
  useEffect(() => {
    const id = setInterval(() => setNow(Date.now()), 15_000);
    return () => clearInterval(id);
  }, []);
  const mins = Math.max(0, Math.ceil((to - now / 1000) / 60));
  return (
    <time>
      {String(Math.floor(mins / 60)).padStart(2, "0")}:{String(mins % 60).padStart(2, "0")}
    </time>
  );
}

const NAV_ICONS = {
  explore: Compass,
  launch: Plus,
  profile: UserRound,
  how: BookOpen,
} as const;

function HeaderNav({
  items,
  active,
  className,
  icons = false,
}: {
  items: [string, string][];
  active: string;
  className: string;
  icons?: boolean;
}) {
  const navRef = useRef<HTMLElement>(null);
  const [indicator, setIndicator] = useState({ x: 0, w: 0, ready: false });

  useLayoutEffect(() => {
    const nav = navRef.current;
    if (!nav) return;
    const measure = () => {
      const current = nav.querySelector<HTMLElement>(`[data-nav="${active}"]`);
      if (!current) return;
      setIndicator({ x: current.offsetLeft, w: current.offsetWidth, ready: true });
    };
    measure();
    const ro = new ResizeObserver(measure);
    ro.observe(nav);
    window.addEventListener("resize", measure);
    return () => {
      ro.disconnect();
      window.removeEventListener("resize", measure);
    };
  }, [active, items]);

  return (
    <nav ref={navRef} className={className} aria-label="Primary">
      <span
        className="navIndicator"
        style={{
          width: indicator.w,
          transform: `translateX(${indicator.x}px)`,
          opacity: indicator.ready ? 1 : 0,
        }}
      />
      {items.map(([k, v]) => {
        const Icon = NAV_ICONS[k as keyof typeof NAV_ICONS];
        return (
          <a key={k} href={"#" + k} data-nav={k} className={active === k ? "active" : ""}>
            {icons && Icon ? <Icon size={18} /> : null}
            {v}
          </a>
        );
      })}
    </nav>
  );
}

function Stat({ title, children }: { title: string; children: ReactNode }) {
  return (
    <div className="between stat">
      <span>{title}</span>
      <b>{children}</b>
    </div>
  );
}
function AddressChip({ value, link = true }: { value: string; link?: boolean }) {
  const [done, set] = useState(false);
  return (
    <span className="flex items-center gap-2 muted">
      {link ? (
        <a href={explorerAddress(value)} target="_blank" rel="noreferrer">
          {value.slice(0, 6) + "…" + value.slice(-4)}
        </a>
      ) : (
        value.slice(0, 6) + "…" + value.slice(-4)
      )}
      <button
        aria-label="Copy address"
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
        {done ? "Copied" : <Copy size={14} />}
      </button>
    </span>
  );
}
const back = (
  <a className="external mb-5" href="#explore">
    <ChevronLeft size={16} />
    Explore coins
  </a>
);

type TxState = { status: "idle" | "pending" | "success" | "error"; hash?: Hex; message?: string };

function TxLine({ tx }: { tx: TxState }) {
  if (tx.status === "idle") return null;
  return (
    <small role="status" className={tx.status === "error" ? "text-orange-400" : ""}>
      {tx.message}{" "}
      {tx.hash && (
        <a className="accent" href={explorerTx(tx.hash)} target="_blank" rel="noreferrer">
          View on Blockscout <ExternalLink size={12} style={{ display: "inline" }} />
        </a>
      )}
    </small>
  );
}

/** Shared wallet helpers: chain guard + tx sender. */
function useTx() {
  const { address, isConnected, chainId: acctChain } = useAccount();
  const chainId = useChainId();
  const { data: walletClient } = useWalletClient();
  const publicClient = usePublicClient();
  const { switchChainAsync } = useSwitchChain();
  const wrongChain = isConnected && (acctChain ?? chainId) !== 4663;
  async function ensureChain() {
    if (wrongChain) await switchChainAsync({ chainId: 4663 });
  }
  return { address, isConnected, wrongChain, walletClient, publicClient, ensureChain };
}

function Token({
  c,
  connect,
}: {
  c: Coin;
  connect: () => void;
}) {
  const [period, frame] = useState("1D"),
    [mode, setMode] = useState("Price"),
    [side, setSide] = useState("Buy"),
    [amount, update] = useState(""),
    [slip, tolerance] = useState("3%");
  const buy = side === "Buy",
    market = mode === "Market cap";
  const tx0 = useTx();
  const { address: user, isConnected } = tx0;
  const sell = useSellStatus(c.address, user);
  const ethBal = useBalance({ address: user, chainId: 4663, query: { enabled: Boolean(user) } });
  const amountIn = parseAmount(amount);
  const [quote, setQuote] = useState<bigint>();
  const [quoteErr, setQuoteErr] = useState("");
  const [tx, setTx] = useState<TxState>({ status: "idle" });
  const [approveStep, setApproveStep] = useState<"token" | "permit2" | "swap">("swap");

  // Live quote from Uniswap v4 Quoter
  useEffect(() => {
    setQuote(undefined);
    setQuoteErr("");
    if (!tx0.publicClient || !HOOK_ADDRESS || !amountIn || amountIn <= 0n) return;
    if (amountIn > 2n ** 128n - 1n) return setQuoteErr("Amount too large.");
    let cancelled = false;
    const t = setTimeout(async () => {
      try {
        const res = (await tx0.publicClient!.simulateContract({
          address: QUOTER,
          abi: quoterAbi,
          functionName: "quoteExactInputSingle",
          args: [
            {
              poolKey: { currency0: "0x0000000000000000000000000000000000000000", currency1: c.address, fee: 0, tickSpacing: 60, hooks: HOOK_ADDRESS! },
              zeroForOne: buy,
              exactAmount: amountIn,
              hookData: "0x",
            },
          ],
        })) as { result: readonly [bigint, bigint] };
        if (!cancelled) setQuote(res.result[0]);
      } catch (e) {
        if (!cancelled) setQuoteErr("Quote unavailable: " + errMsg(e));
      }
    }, 350);
    return () => {
      cancelled = true;
      clearTimeout(t);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [amountIn?.toString(), buy, c.address]);

  // Sell approval state (token -> Permit2, Permit2 -> UniversalRouter)
  useEffect(() => {
    if (buy || !user || !tx0.publicClient || !amountIn) return setApproveStep("swap");
    let cancelled = false;
    (async () => {
      try {
        const pc = tx0.publicClient!;
        const a = (await pc.readContract({ address: c.address, abi: erc20Abi, functionName: "allowance", args: [user, PERMIT2] })) as bigint;
        if (a < amountIn) return !cancelled && setApproveStep("token");
        const p = (await pc.readContract({
          address: PERMIT2,
          abi: permit2Abi,
          functionName: "allowance",
          args: [user, c.address, UNIVERSAL_ROUTER],
        })) as readonly [bigint, number, number];
        if (p[0] < amountIn || Number(p[1]) < Date.now() / 1000 + 60) return !cancelled && setApproveStep("permit2");
        if (!cancelled) setApproveStep("swap");
      } catch {
        /* ignore */
      }
    })();
    return () => {
      cancelled = true;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [buy, user, amountIn?.toString(), c.address, tx.status]);

  const slipBps = BigInt(parseInt(slip) * 100);
  const minOut = quote !== undefined ? (quote * (10_000n - slipBps)) / 10_000n : undefined;
  const st = sell.data;
  const outLabel = (v: bigint | undefined) =>
    v === undefined ? "—" : buy ? fmtTok(v) + " " + c.symbol : fmtEth(v, 8) + " ETH";

  let error = "";
  if (amount && amountIn === undefined) error = "Enter a valid amount.";
  else if (buy && amountIn && ethBal.data && amountIn > ethBal.data.value) error = "Insufficient ETH balance.";
  else if (!buy && amountIn && st && amountIn > st.totalBalance) error = "Insufficient " + c.symbol + " balance.";
  else if (!buy && amountIn && st && amountIn > st.remainingToday)
    error =
      "That's more than your PPP Exit for today. You can sell " +
      fmtTok(st.remainingToday) +
      " " +
      c.symbol +
      " right now.";

  async function submit() {
    if (!isConnected) return connect();
    if (!IS_CONFIGURED || !HOOK_ADDRESS) return;
    if (!amountIn || amountIn <= 0n || error) return;
    const { walletClient, publicClient } = tx0;
    if (!walletClient || !publicClient || !user) return;
    try {
      await tx0.ensureChain();
      if (!buy && approveStep === "token") {
        setTx({ status: "pending", message: "Approve " + c.symbol + " for Permit2 in your wallet…" });
        const h = await walletClient.writeContract({
          address: c.address,
          abi: erc20Abi,
          functionName: "approve",
          args: [PERMIT2, 2n ** 256n - 1n],
          chain: walletClient.chain,
          account: user,
        });
        setTx({ status: "pending", hash: h, message: "Waiting for Permit2 approval…" });
        await publicClient.waitForTransactionReceipt({ hash: h });
        setApproveStep("permit2");
        setTx({ status: "success", hash: h, message: "Token approved for Permit2. Next: approve the router." });
        return;
      }
      if (!buy && approveStep === "permit2") {
        setTx({ status: "pending", message: "Approve the UniversalRouter in Permit2…" });
        const h = await walletClient.writeContract({
          address: PERMIT2,
          abi: permit2Abi,
          functionName: "approve",
          args: [c.address, UNIVERSAL_ROUTER, 2n ** 160n - 1n, Math.floor(Date.now() / 1000) + 30 * 86400],
          chain: walletClient.chain,
          account: user,
        });
        setTx({ status: "pending", hash: h, message: "Waiting for router approval…" });
        await publicClient.waitForTransactionReceipt({ hash: h });
        setApproveStep("swap");
        setTx({ status: "success", hash: h, message: "Router approved. Now press Sell." });
        return;
      }
      if (minOut === undefined) return setTx({ status: "error", message: "No live quote yet. Wait for the estimate." });
      const { commands, inputs } = buildV4ExactInSwap({
        token: c.address,
        hook: HOOK_ADDRESS,
        zeroForOne: buy,
        amountIn,
        minOut,
      });
      setTx({ status: "pending", message: "Confirm the " + side.toLowerCase() + " in your wallet…" });
      const h = await walletClient.writeContract({
        address: UNIVERSAL_ROUTER,
        abi: universalRouterAbi,
        functionName: "execute",
        args: [commands, inputs, BigInt(Math.floor(Date.now() / 1000) + 600)],
        value: buy ? amountIn : 0n,
        chain: walletClient.chain,
        account: user,
      });
      setTx({ status: "pending", hash: h, message: "Transaction submitted…" });
      const rcpt = await publicClient.waitForTransactionReceipt({ hash: h });
      if (rcpt.status === "success") {
        setTx({ status: "success", hash: h, message: side + " confirmed." });
        update("");
        sell.refetch();
        ethBal.refetch();
      } else setTx({ status: "error", hash: h, message: "Transaction reverted." });
    } catch (e) {
      setTx({ status: "error", message: errMsg(e) });
    }
  }

  const taxPct = c.taxMode === 0 ? 0 : c.creatorTaxBps / 100;
  const actionLabel = !isConnected
    ? "Connect wallet"
    : tx0.wrongChain
      ? "Switch to Robinhood Chain"
      : !buy && approveStep === "token"
        ? "Approve " + c.symbol
        : !buy && approveStep === "permit2"
          ? "Approve router (Permit2)"
          : side + " " + c.symbol;
  const disabled =
    tx.status === "pending" ||
    (isConnected && IS_CONFIGURED && (!amountIn || !!error) && !(isConnected && !buy && approveStep !== "swap" && !!amountIn && !error)) ||
    (isConnected && !IS_CONFIGURED);

  const resetAt = st && st.windowResetAt > 0n ? Number(st.windowResetAt) : undefined;

  return (
    <>
      {back}
      <div className="between mb-7 flex-wrap">
        <div className="identity">
          <Avatar c={c} size={58} />
          <div>
            <h1>
              {c.name} <span className="muted">${c.symbol}</span>
            </h1>
            <AddressChip value={c.address} />
          </div>
        </div>
        <div className="flex flex-wrap gap-3">
          <a className="btn" href={explorerAddress(c.address)} target="_blank" rel="noreferrer">
            Blockscout <ArrowUpRight size={16} />
          </a>
        </div>
      </div>
      <div className="columns">
        <div className="panel stack">
          <div className="between flex-wrap">
            <div>
              <h1>{market ? shortUsd(c.mcapUsd) : "$" + fmtPrice(c.priceUsd)}</h1>
              <Change c={c} /> <small>24h</small>
            </div>
            <Tabs items={["Price", "Market cap"]} value={mode} on={setMode} />
          </div>
          <Graph c={c} period={period} market={market} />
          {!c.history.length && <small>No trades in the last 24 hours. The chart shows the current price.</small>}
          <Tabs items={["15M", "1H", "4H", "1D", "ALL"]} value={period} on={frame} />
          <hr />
          <Stat title="Market cap">{shortUsd(c.mcapUsd)}</Stat>
          <Stat title="24h volume">{shortUsd(c.vol24hUsd)}</Stat>
          <Stat title="Price in ETH">{fmtPrice(c.priceEth)} ETH</Stat>
          <Stat title="Supply">1 billion</Stat>
          <Stat title="Creator tax">{taxPct ? taxPct + "% · " + taxModeLabel(c.taxMode) : "None"}</Stat>
          <Stat title="Creator">
            <AddressChip value={c.creator} />
          </Stat>
          <Stat title="Launched">{ageLabel(c.launchedAt) || "—"}</Stat>
          <p className="flex items-center gap-2">
            <LockKeyhole size={16} /> Locked pool. No owner.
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
                setTx({ status: "idle" });
              }}
            />
            <label>
              {side} amount · {buy ? "ETH" : c.symbol}
              <input
                type="number"
                step="any"
                min="0"
                placeholder="0.00"
                value={amount}
                onChange={(e) => update(e.target.value)}
              />
            </label>
            {isConnected && (
              <small>
                Balance:{" "}
                {buy
                  ? ethBal.data
                    ? fmtEth(ethBal.data.value, 5) + " ETH"
                    : "—"
                  : st
                    ? fmtTok(st.totalBalance) + " " + c.symbol
                    : "—"}
                {!buy && st && (
                  <>
                    {" · "}
                    <button className="accent" onClick={() => update(formatUnits(st.remainingToday, 18))}>
                      Max sell today
                    </button>
                  </>
                )}
              </small>
            )}
            <Stat title="You get">{outLabel(quote)}</Stat>
            <small>Slippage tolerance</small>
            <Tabs items={["1%", "3%", "5%", "10%"]} value={slip} on={tolerance} />
            <Stat title="Minimum output">{outLabel(minOut)}</Stat>
            <Stat title="Fee">
              {c.taxMode === 2 ? "1% ETH + " + taxPct + "% token burn" : fmt(1 + taxPct) + "%"}
            </Stat>
            {quoteErr && <p className="text-orange-400">{quoteErr}</p>}
            {error && <p className="text-orange-400">{error}</p>}
            <button className="btn primary" disabled={disabled} onClick={submit}>
              {tx.status === "pending" ? "Waiting…" : actionLabel}
            </button>
            <small>This is a PPP coin. You sell 1/30 of your bag a day, fully out in 30 days.</small>
            <TxLine tx={tx} />
          </section>
          <section className="panel stack">
            <h2>PPP Exit</h2>
            {!isConnected ? (
              <>
                <p>Connect your wallet to see how much you can sell today.</p>
                <button className="btn" onClick={connect}>
                  Connect wallet
                </button>
              </>
            ) : !st ? (
              <p>{sell.error ? "Could not read your PPP Exit." : "Loading your PPP Exit…"}</p>
            ) : (
              <>
                <p className="paceLine">
                  You can sell <b>{fmtTok(st.remainingToday)}</b> today ·{" "}
                  {resetAt ? (
                    <>
                      resets in <ResetHM to={resetAt} />
                    </>
                  ) : (
                    "window starts on your first sell"
                  )}{" "}
                  · {st.daysLeft > 0n ? "out in " + st.daysLeft.toString() + (st.daysLeft === 1n ? " day" : " days") : "out in 30 days"}
                </p>
                <Stat title="Sold today">
                  {fmtTok(st.soldInWindow)} / {fmtTok(st.pumpPace)}
                </Stat>
                <progress value={Number(st.soldInWindow)} max={Number(st.pumpPace) || 1} />
                <Stat title="Your balance">
                  {fmtTok(st.totalBalance)} {c.symbol}
                </Stat>
                <Stat title="PPP Exit per day">{fmtTok(st.pumpPace)}</Stat>
              </>
            )}
            <small>Everyone can sell 1/30 of their bag per day. Every bag is out in 30 days.</small>
            <a className="muted" href="#how">
              How PPP Exit works <ArrowUpRight size={13} />
            </a>
          </section>
        </div>
      </div>
    </>
  );
}

async function artworkDataUrl(file: File): Promise<string> {
  const bitmap = await createImageBitmap(file);
  const size = 256;
  const canvas = document.createElement("canvas");
  canvas.width = size;
  canvas.height = size;
  const ctx = canvas.getContext("2d");
  if (!ctx) return "";
  const scale = Math.max(size / bitmap.width, size / bitmap.height);
  const w = bitmap.width * scale;
  const h = bitmap.height * scale;
  ctx.fillStyle = "#0d0f0e";
  ctx.fillRect(0, 0, size, size);
  ctx.drawImage(bitmap, (size - w) / 2, (size - h) / 2, w, h);
  bitmap.close();
  return canvas.toDataURL("image/jpeg", 0.84);
}

function Launch({ connect }: { connect: () => void }) {
  const [name, setName] = useState(""),
    [t, setT] = useState(""),
    [url, setUrl] = useState(""),
    [description, setDescription] = useState(""),
    [artData, setArtData] = useState(""),
    [filePreview, setFilePreview] = useState(""),
    [socialOpen, setSocialOpen] = useState(false),
    [twitter, setTwitter] = useState(""),
    [telegram, setTelegram] = useState(""),
    [website, setWebsite] = useState(""),
    [devOn, setDevOn] = useState(false),
    [dev, setDev] = useState("0"),
    [tax, setTax] = useState(0),
    [dest, setDest] = useState("Creator ETH"),
    [slip, setSlip] = useState("5%");
  const fileRef = useRef<HTMLInputElement>(null);
  const [tx, setTx] = useState<TxState>({ status: "idle" });
  const [launched, setLaunched] = useState<Address>();
  const tx0 = useTx();
  const { isConnected } = tx0;
  const fee = useLaunchFee();
  const { ethUsd, refetch } = useCoins();
  const feeEth = fee.data !== undefined ? toNum(fee.data) : ethUsd ? 3 / ethUsd : 0;
  const devEth = devOn ? Math.max(+dev || 0, 0) : 0;
  const rate = (ethUsd || 0) * (1 - (1 + (dest === "Creator ETH" ? tax : 0)) / 100);
  const net = devEth * rate;
  const fraction = net > 0 ? net / (4500 + net) : 0;
  const previewImg = filePreview || imageSrc(url) || artData || undefined;
  const metadataURI = url.trim() || artData;
  const creatorTax = tax;
  const totalSwapFee = 1 + creatorTax;

  async function onArtwork(file: File | undefined) {
    if (!file || !file.type.startsWith("image/")) return;
    if (filePreview) URL.revokeObjectURL(filePreview);
    setFilePreview(URL.createObjectURL(file));
    try {
      setArtData(await artworkDataUrl(file));
    } catch {
      setArtData("");
    }
  }

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    if (!isConnected) return connect();
    if (!IS_CONFIGURED || !FACTORY_ADDRESS) return;
    if (!name.trim() || !t.trim()) return setTx({ status: "error", message: "Enter a token name and ticker." });
    const { walletClient, publicClient, address: user } = tx0;
    if (!walletClient || !publicClient || !user) return;
    try {
      await tx0.ensureChain();
      const launchFee =
        fee.data ??
        ((await publicClient.readContract({
          address: FACTORY_ADDRESS,
          abi: factoryAbi as never,
          functionName: "getLaunchFeeWei",
        } as never)) as bigint);
      const devBuyWei = devOn ? (parseAmount(dev) ?? 0n) : 0n;
      const taxBps = dest === "None" ? 0 : Math.round(tax * 100);
      const taxMode = taxBps === 0 ? 0 : dest === "Auto-Burn for Holders" ? 2 : 1;
      if (taxBps > 300) return setTx({ status: "error", message: "Creator tax max is 3%." });
      const params = { name: name.trim(), symbol: t.trim(), metadataURI, creatorTaxBps: taxBps, taxMode };
      setTx({ status: "pending", message: "Confirm the launch in your wallet…" });
      let hash: Hex;
      if (devBuyWei > 0n) {
        // Estimate dev tokens out via simulation for a slippage-protected minDevTokensOut.
        const sim = (await publicClient.simulateContract({
          address: FACTORY_ADDRESS,
          abi: factoryAbi as never,
          functionName: "launchToken",
          args: [params, devBuyWei, 0n],
          value: launchFee + devBuyWei,
          account: user,
        } as never)) as { result: readonly [Address, Hex, bigint] };
        const est = sim.result[2];
        const minOut = (est * BigInt(10_000 - parseInt(slip) * 100)) / 10_000n;
        hash = await walletClient.writeContract({
          address: FACTORY_ADDRESS,
          abi: factoryAbi as never,
          functionName: "launchToken",
          args: [params, devBuyWei, minOut],
          value: launchFee + devBuyWei,
          chain: walletClient.chain,
          account: user,
        } as never);
      } else {
        hash = await walletClient.writeContract({
          address: FACTORY_ADDRESS,
          abi: factoryAbi as never,
          functionName: "launchToken",
          args: [params],
          value: launchFee,
          chain: walletClient.chain,
          account: user,
        } as never);
      }
      setTx({ status: "pending", hash, message: "Launch submitted…" });
      const rcpt = await publicClient.waitForTransactionReceipt({ hash });
      if (rcpt.status !== "success") return setTx({ status: "error", hash, message: "Launch reverted." });
      const evs = parseEventLogs({ abi: factoryAbi as never, logs: rcpt.logs, eventName: "TokenLaunched" } as never) as unknown as {
        args: { token: Address };
      }[];
      const token = evs[0]?.args.token;
      setLaunched(token);
      setTx({ status: "success", hash, message: "Coin launched" + (token ? ": " + shortAddr(token) : ".") });
      refetch();
    } catch (e) {
      setTx({ status: "error", message: errMsg(e) });
    }
  }

  return (
    <div className="launchPage">
      {back}
      <p className="howEyebrow">Launch</p>
      <h1>Launch a coin</h1>
      <p className="howLead">Built for real communities, not 10-minute rugs. Every holder, dev or buyer, exits at 1/30 a day.</p>
      <p className="howLead">1 billion tokens. Starts at $4,500. Liquidity stays locked.</p>
      <form className="launchLayout" onSubmit={submit}>
        <div className="launchMain">
          <section className="launchCard">
            <div className="launchCardHead">
              <span>1</span>
              <h2>Coin</h2>
            </div>
            <div className="launchIdentity">
              <button
                type="button"
                className="artDrop"
                onClick={() => fileRef.current?.click()}
                onDragOver={(e) => e.preventDefault()}
                onDrop={(e) => {
                  e.preventDefault();
                  void onArtwork(e.dataTransfer.files[0]);
                }}
              >
                {previewImg ? (
                  <img src={previewImg} alt="" />
                ) : (
                  <>
                    <ImagePlus size={22} />
                    <small>Upload artwork</small>
                  </>
                )}
              </button>
              <input
                ref={fileRef}
                type="file"
                accept="image/*"
                hidden
                onChange={(e) => void onArtwork(e.target.files?.[0])}
              />
              <div className="launchFields">
                <label>
                  Token name
                  <input value={name} required maxLength={32} placeholder="Hood Dog" onChange={(e) => setName(e.target.value)} />
                </label>
                <label>
                  Ticker
                  <span className="tickerField">
                    <i>$</i>
                    <input
                      required
                      value={t}
                      pattern="[a-zA-Z0-9]+"
                      maxLength={10}
                      placeholder="HOOD"
                      onChange={(e) => setT(e.target.value.toUpperCase())}
                    />
                  </span>
                </label>
              </div>
            </div>
            <label>
              Description
              <textarea
                value={description}
                maxLength={180}
                rows={3}
                placeholder="One line for the card."
                onChange={(e) => setDescription(e.target.value)}
              />
            </label>
            <label>
              Image URL
              <input
                type="url"
                pattern="https?://.+"
                placeholder="https:// image link"
                value={url}
                onChange={(e) => setUrl(e.target.value)}
              />
            </label>
            <button type="button" className="socialToggle" onClick={() => setSocialOpen((v) => !v)} aria-expanded={socialOpen}>
              Social links
              <small>Optional</small>
              <ChevronDown size={16} className={socialOpen ? "open" : ""} />
            </button>
            {socialOpen && (
              <div className="socialGrid">
                <label>
                  X / Twitter
                  <input value={twitter} placeholder="https://x.com/…" onChange={(e) => setTwitter(e.target.value)} />
                </label>
                <label>
                  Telegram
                  <input value={telegram} placeholder="https://t.me/…" onChange={(e) => setTelegram(e.target.value)} />
                </label>
                <label>
                  Website
                  <input value={website} placeholder="https://…" onChange={(e) => setWebsite(e.target.value)} />
                </label>
              </div>
            )}
          </section>

          <section className="launchCard">
            <div className="launchCardHead">
              <span>2</span>
              <h2>Tax and dev buy</h2>
            </div>
            <div className="between">
              <div>
                <h3>Creator tax</h3>
                <small>0% to 3%, locked forever at launch</small>
              </div>
              <b className="accent">{totalSwapFee}% total fee</b>
            </div>
            <div className="presetRow" role="group" aria-label="Creator swap tax">
              {[0, 1, 2, 3].map((n) => (
                <button
                  key={n}
                  type="button"
                  className={tax === n ? "active" : ""}
                  onClick={() => {
                    setTax(n);
                    if (n === 0) setDest("Creator ETH");
                  }}
                >
                  {n}%
                </button>
              ))}
            </div>
            {tax > 0 && (
              <label>
                Tax destination
                <select value={dest} onChange={(e) => setDest(e.target.value)}>
                  <option>Creator ETH</option>
                  <option>Auto-Burn for Holders</option>
                </select>
              </label>
            )}
            <div className="between launchSplit">
              <div>
                <h3>Dev buy</h3>
                <small>Optional</small>
              </div>
              <label className="flex items-center gap-2">
                <input
                  type="checkbox"
                  checked={devOn}
                  onChange={(e) => {
                    setDevOn(e.target.checked);
                    if (!e.target.checked) setDev("0");
                  }}
                />
                Enable
              </label>
            </div>
            {devOn && (
              <>
                <label>
                  Amount in ETH
                  <input
                    type="number"
                    min="0"
                    step="any"
                    value={dev}
                    onChange={(e) => setDev(e.target.value)}
                  />
                </label>
                <div className="presetRow" role="group" aria-label="Dev buy amount">
                  {["0.05", "0.1", "0.25", "0.5"].map((n) => (
                    <button key={n} type="button" className={dev === n ? "active" : ""} onClick={() => setDev(n)}>
                      {n} ETH
                    </button>
                  ))}
                </div>
                <small>
                  About {fmt(Math.round(fraction * 1e9))} tokens, {(100 * fraction).toFixed(2)}% of supply. Rough estimate.
                </small>
                <small>Slippage</small>
                <Tabs items={["1%", "3%", "5%", "10%"]} value={slip} on={setSlip} />
              </>
            )}
            <p className="launchNote">Buy in on the first block. No free dev supply. Same PPP Exit as everyone else. Out in 30 days.</p>
          </section>
        </div>

        <aside className="launchAside">
          <section className="launchCard launchPreview">
            <small>Explore preview</small>
            <article className="coin previewCoin">
              <div className="identity">
                <Avatar
                  c={{
                    metadataURI: previewImg || "",
                    symbol: t || "?",
                    address: "0x0000000000000000000000000000000000000000",
                  }}
                  size={46}
                />
                <div className="min-w-0">
                  <b>{name || "Token name"}</b>
                  <small>${t || "TICKER"}</small>
                </div>
              </div>
              <p>{description || "Your line shows up here."}</p>
              {(twitter || telegram || website) && (
                <small>
                  {[twitter && "X", telegram && "Telegram", website && "Website"].filter(Boolean).join(" · ")}
                </small>
              )}
            </article>
          </section>
          <section className="launchCard">
            <h2>Launch summary</h2>
            <Stat title="Network">Robinhood Chain</Stat>
            <Stat title="Pool">Uniswap v4</Stat>
            <Stat title="Supply">1B, no owner</Stat>
            <Stat title="Starting market cap">$4,500, liquidity locked</Stat>
            <Stat title="PPP Exit">1/30 of the bag per day, out in 30 days</Stat>
            <Stat title="Launch fee">{feeEth ? "$3 (" + feeEth.toFixed(6) + " ETH)" : "$3 in ETH"}</Stat>
            <Stat title="Creator tax">{creatorTax}%</Stat>
            <Stat title="Dev buy">{devEth} ETH</Stat>
            <Stat title="Total due">{(devEth + feeEth).toFixed(6)} ETH</Stat>
            <button
              className="btn primary"
              type={isConnected ? "submit" : "button"}
              onClick={isConnected ? undefined : connect}
              disabled={tx.status === "pending" || (isConnected && !IS_CONFIGURED)}
            >
              {!isConnected
                ? "Connect wallet"
                : tx0.wrongChain
                  ? "Switch to Robinhood Chain"
                  : tx.status === "pending"
                    ? "Waiting…"
                    : "Launch coin"}
            </button>
            <TxLine tx={tx} />
            {launched && (
              <a className="accent" href={"#token/" + launched}>
                Open {shortAddr(launched)} <ArrowUpRight size={13} />
              </a>
            )}
            <a className="muted" href="#how">
              How it works <ArrowUpRight size={13} />
            </a>
          </section>
        </aside>
      </form>
    </div>
  );
}

function Dashboard({ tab, connect, coins }: { tab: string; connect: () => void; coins: Coin[] }) {
  const tx0 = useTx();
  const { address: user, isConnected } = tx0;
  const ethBal = useBalance({ address: user, chainId: 4663, query: { enabled: Boolean(user) } });
  const [balances, setBalances] = useState<Record<string, bigint>>({});
  const [remaining, setRemaining] = useState<Record<string, { rem: bigint; pace: bigint }>>({});
  const [claimable, setClaimable] = useState<bigint>();
  const [tx, setTx] = useState<TxState>({ status: "idle" });
  const hold = tab === "Holdings",
    fees = tab === "Creator fees";

  useEffect(() => {
    const pc = tx0.publicClient;
    if (!pc || !user || !coins.length) return;
    let cancelled = false;
    (async () => {
      const b: Record<string, bigint> = {};
      const r: Record<string, { rem: bigint; pace: bigint }> = {};
      await Promise.all(
        coins.map(async (c) => {
          try {
            const s = (await pc.readContract({
              address: c.address,
              abi: [
                {
                  type: "function",
                  name: "getDailySellStatus",
                  stateMutability: "view",
                  inputs: [{ name: "user", type: "address" }],
                  outputs: [
                    { type: "uint256" },
                    { type: "uint256" },
                    { type: "uint256" },
                    { type: "uint256" },
                    { type: "uint256" },
                    { type: "bool" },
                  ],
                },
              ] as const,
              functionName: "getDailySellStatus",
              args: [user],
            })) as readonly bigint[];
            b[c.address] = s[0];
            // PPP Exit 6-tuple: [0] balance, [1] pace, [2] sold, [3] remaining today, [4] reset, [5] dust
            r[c.address] = { rem: s[3], pace: s[1] };
          } catch {
            /* ignore */
          }
        }),
      );
      if (!cancelled) {
        setBalances(b);
        setRemaining(r);
      }
    })();
    return () => {
      cancelled = true;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user, coins, tx.status]);

  useEffect(() => {
    const pc = tx0.publicClient;
    if (!pc || !user || !FEE_VAULT_ADDRESS) return;
    pc.readContract({ address: FEE_VAULT_ADDRESS, abi: feeVaultAbi as never, functionName: "creatorBalances", args: [user] } as never)
      .then((v) => setClaimable(v as bigint))
      .catch(() => setClaimable(undefined));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [user, tx.status]);

  const held = coins.filter((c) => (balances[c.address] ?? 0n) > 0n);
  const launched = coins.filter((c) => user && c.creator.toLowerCase() === user.toLowerCase());
  const portfolioUsd = held.reduce((s, c) => s + toNum(balances[c.address]) * c.priceUsd, 0);

  async function claim() {
    if (!IS_CONFIGURED || !FEE_VAULT_ADDRESS) return;
    const { walletClient, publicClient } = tx0;
    if (!walletClient || !publicClient || !user) return;
    try {
      await tx0.ensureChain();
      setTx({ status: "pending", message: "Confirm the claim in your wallet…" });
      const h = await walletClient.writeContract({
        address: FEE_VAULT_ADDRESS,
        abi: feeVaultAbi as never,
        functionName: "claimCreatorFees",
        chain: walletClient.chain,
        account: user,
      } as never);
      setTx({ status: "pending", hash: h, message: "Claim submitted…" });
      const rcpt = await publicClient.waitForTransactionReceipt({ hash: h });
      setTx(
        rcpt.status === "success"
          ? { status: "success", hash: h, message: "Creator fees claimed." }
          : { status: "error", hash: h, message: "Claim reverted." },
      );
    } catch (e) {
      setTx({ status: "error", message: errMsg(e) });
    }
  }

  if (!isConnected || !user)
    return (
      <section className="panel stack max-w-xl mx-auto my-16 text-center">
        <h1>{fees ? tab : "Wallet profile"}</h1>
        <p>Connect your wallet to see balances and creator fees.</p>
        <button className="btn primary" onClick={connect}>
          Connect wallet
        </button>
      </section>
    );
  return (
    <div className="stack">
      <div className="between flex-wrap">
        <h1>Wallet profile</h1>
        <AddressChip value={user} />
      </div>
      <div className="panel between flex-wrap">
        {[
          ["Holdings value", "$" + fmt(portfolioUsd)],
          ["Robinhood Chain", ethBal.data ? fmtEth(ethBal.data.value, 5) + " ETH" : "—"],
          ["Coins held", String(held.length)],
          ["Coins launched", String(launched.length)],
          ["Claimable creator fees", claimable !== undefined ? fmtEth(claimable, 6) + " ETH" : "—"],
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
            (location.hash = s === "Creator fees" ? "fees" : s === "Holdings" ? "profile" : "profile/launched")
          }
        />
      </div>
      {fees ? (
        <section className="panel stack">
          <h2>Creator fees</h2>
          <small>ETH ready to claim</small>
          <h1 className="accent">{claimable !== undefined ? fmtEth(claimable, 6) : "—"} ETH</h1>
          <p>Tax from coins you launched, paid in ETH.</p>
          <button
            className="btn primary justify-self-start"
            disabled={!IS_CONFIGURED || !claimable || claimable === 0n || tx.status === "pending"}
            onClick={claim}
          >
            {tx.status === "pending" ? "Waiting…" : "Claim creator fees"}
          </button>
          <TxLine tx={tx} />
        </section>
      ) : (
        <div className="panel overflow-auto">
          <table>
            <thead>
              <tr>
                {(hold
                  ? ["Token", "24h chart", "Balance", "Value", "24h", "Left today", ""]
                  : ["Token", "Market cap", "24h volume", "Creator tax", ""]
                ).map((s, i) => (
                  <th key={i}>{s}</th>
                ))}
              </tr>
            </thead>
            <tbody>
              {(hold ? held : launched).map((c) => (
                <tr key={c.address}>
                  <td>
                    <a className="identity" href={"#token/" + c.address}>
                      <Avatar c={c} size={36} />${c.symbol}
                    </a>
                  </td>
                  {hold ? (
                    <>
                      <td>
                        <Graph c={c} />
                      </td>
                      <td>{fmtTok(balances[c.address])}</td>
                      <td>${fmt(toNum(balances[c.address]) * c.priceUsd)}</td>
                      <td>
                        <Change c={c} />
                      </td>
                      <td>
                        {remaining[c.address]
                          ? fmtTok(remaining[c.address].rem) + " / " + fmtTok(remaining[c.address].pace)
                          : "—"}
                      </td>
                    </>
                  ) : (
                    <>
                      <td>{shortUsd(c.mcapUsd)}</td>
                      <td>{shortUsd(c.vol24hUsd)}</td>
                      <td>{c.taxMode ? c.creatorTaxBps / 100 + "%" : "0%"}</td>
                    </>
                  )}
                  <td>
                    <a className="accent" href={"#token/" + c.address}>
                      {hold ? "Trade" : "View"} <ArrowUpRight size={13} />
                    </a>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          {!(hold ? held : launched).length && (
            <p className="mt-4">
              {hold ? "You don’t hold any PPP coins yet." : "You haven’t launched any PPP coins yet."}
            </p>
          )}
        </div>
      )}
    </div>
  );
}

function HowItWorks({ coins }: { coins: Coin[] }) {
  const vault = useVault();
  const v = vault.data;
  const winner = v && v.lastPumpWinner && !/^0x0{40}$/i.test(v.lastPumpWinner) ? v.lastPumpWinner : undefined;
  const winnerCoin = winner ? coins.find((c) => c.address.toLowerCase() === winner.toLowerCase()) : undefined;
  return (
    <div className="howPage">
      <p className="howEyebrow">How it works</p>
      <h1>Player Pump Player.</h1>
      <p className="howLead">
        Most launchpads are 10-minute PvP casinos, where a dev or whale nukes the chart before a community even
        exists. PPP is where you launch a coin meant to last, on Robinhood Chain. Every holder, whether a dev, a whale
        or a small buyer, sells at most 1/30 of their bag a day. No one-candle rugs, and a community gets time to build.
      </p>

      <section className="howCard">
        <h2>PPP Exit</h2>
        <p className="howDca">
          PPP Exit is a built-in DCA out. You sell a bit every day and exit the coin over 30 days without dumping the
          chart, so nobody nukes the price on everyone else.
        </p>
        <p>
          Everyone can sell 1/30 of their bag every 24 hours. Big bag or small, you're fully out in 30 days. If you buy a coin, you're in it for the ride.
        </p>
        <ul>
          <li>There's no cap. A bigger bag sells more each day, but still takes 30 days.</li>
          <li>Splitting across wallets doesn't help. Your sell speed moves with the coins when you send them.</li>
          <li>Coins you receive sell right away, at the sender's pace. No waiting period.</li>
          <li>Sending coins to another wallet is never blocked.</li>
          <li>Your daily window resets 24 hours after your first sell.</li>
        </ul>
        <PumpPaceExplainer />
      </section>

      <section className="howCard">
        <h2>Why some scanners flag PPP coins</h2>
        <p>
          Some automated scanners test a coin by simulating a buy and then trying to sell 100% of it in the same block.
          PPP blocks that on purpose. That does not mean the coin is a honeypot.
        </p>
        <ul>
          <li>Every holder can sell 1/30 of their bag every 24 hours.</li>
          <li>Wallet-to-wallet transfers are always open.</li>
          <li>There is no owner and no mint.</li>
          <li>Liquidity is permanently locked.</li>
        </ul>
      </section>

      <section className="howCard">
        <h2>Fair launch on Uniswap v4</h2>
        <p>
          Every coin launches with 1B fixed supply, no owner, and a $4,500 starting market cap, straight into a locked Uniswap v4 pool. No bonding curve.
        </p>
        <ul>
          <li>Launch costs $3 in ETH.</li>
          <li>Creators can set a 0% to 3% swap tax.</li>
          <li>Creators can buy in at launch. No free dev tokens.</li>
        </ul>
      </section>

      <section className="howCard">
        <h2>1% swap fee and daily pump</h2>
        <p>
          Every swap takes a 1% launchpad fee. 50% goes to treasury, 30% buys and burns $PPP, and 20% funds the 24h Community Pump pot.
        </p>
        <ul>
          <li>The team hand-picks one coin each day.</li>
          <li>The pump buys that coin and burns it.</li>
          <li>The pot cannot be pulled out as ETH.</li>
        </ul>
        <div className="howStats">
          <Stat title="Pump pot">{v ? fmtEth(v.dailyPumpPot, 4) + " ETH" : "—"}</Stat>
          <Stat title="Last winner">
            {winner ? (
              <>
                {winnerCoin ? "$" + winnerCoin.symbol : shortAddr(winner)} · {fmtEth(v!.lastPumpEth, 4)} ETH
              </>
            ) : (
              "None yet"
            )}
          </Stat>
          <Stat title="$PPP burn pot">{v ? fmtEth(v.pppBuyBurnPot, 4) + " ETH" : "—"}</Stat>
        </div>
      </section>

      <div className="howCta">
        <a className="btn primary" href="#launch">
          <Plus size={18} />
          Launch a coin
        </a>
        <a className="howFeesLink" href="#fees">
          Claim creator fees <ArrowUpRight size={13} />
        </a>
      </div>
      <small>Locked liquidity stops the pool from being pulled. It does not stop trading losses.</small>
    </div>
  );
}

export default function App() {
  const [hash, route] = useState(location.hash),
    [msg, say] = useState(""),
    [modal, open] = useState("");
  const dialog = useRef<HTMLDialogElement>(null),
    timer = useRef(0);
  const { address, isConnected } = useAccount();
  const chainId = useChainId();
  const { connectors, connectAsync, isPending: connecting } = useConnect();
  const { switchChainAsync } = useSwitchChain();
  const walletAuth = useWalletAuth();
  const [walletErr, setWalletErr] = useState("");
  const { coins, ethUsd, isLoading, error } = useCoins();
  const [headerHidden, setHeaderHidden] = useState(false);
  const [headerScrolled, setHeaderScrolled] = useState(false);

  useEffect(() => {
    const change = () => {
      route(location.hash);
      window.scrollTo(0, 0);
      setHeaderHidden(false);
    };
    window.addEventListener("hashchange", change);
    return () => window.removeEventListener("hashchange", change);
  }, []);
  useEffect(() => {
    let last = window.scrollY;
    let anchor = last; // where the current scroll direction started
    let dir = 0;
    let ticking = false;
    const onScroll = () => {
      if (ticking) return;
      ticking = true;
      requestAnimationFrame(() => {
        ticking = false;
        const y = Math.max(0, window.scrollY);
        setHeaderScrolled(y > 4);
        const mobile = window.matchMedia("(max-width: 768px)").matches;
        if (!mobile || y <= 56) {
          setHeaderHidden(false);
          last = anchor = y;
          dir = 0;
          return;
        }
        const d = y > last ? 1 : y < last ? -1 : 0;
        if (d !== 0 && d !== dir) {
          dir = d;
          anchor = last;
        }
        // Small threshold so tiny jitters don't flip the bar.
        if (dir === 1 && y - anchor > 12) setHeaderHidden(true);
        else if (dir === -1 && anchor - y > 8) setHeaderHidden(false);
        last = y;
      });
    };
    window.addEventListener("scroll", onScroll, { passive: true });
    return () => window.removeEventListener("scroll", onScroll);
  }, []);
  const [page = "explore", key] = hash.slice(1).split("?")[0].split("/");
  const active =
    !page || page === "token" || page === "coin" ? "explore" : page === "how-it-works" ? "how" : page;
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
  const connect = () => {
    if (walletAuth.privyEnabled && !isConnected) {
      walletAuth.login();
      return;
    }
    show("Wallet");
  };
  const rules = () => {
    location.hash = "how";
  };

  const tokenCoin = useMemo(() => {
    if (page !== "token" || !key) return undefined;
    const k = decodeURIComponent(key).toLowerCase();
    return coins.find((c) => c.address.toLowerCase() === k);
  }, [page, key, coins]);
  const previewLive = !isLoading && !error && coins.length === 0;
  const previewDetail = page === "coin" && key ? previewCoin(decodeURIComponent(key)) : undefined;
  const tab = page === "fees" ? "Creator fees" : key === "launched" ? "Coins launched" : "Holdings";
  const navItems: [string, string][] = [
    ["explore", "Explore"],
    ["launch", "Launch"],
    ...(isConnected ? ([["profile", "Profile"]] as [string, string][]) : []),
    ["how", "How it works"],
  ];
  const mobileNavItems: [string, string][] = [
    ["explore", "Explore"],
    ["launch", "Launch"],
    ["how", "How it works"],
  ];

  async function doConnect() {
    setWalletErr("");
    const c = connectors[0];
    if (!c) return setWalletErr("No browser wallet found. Install MetaMask or another injected wallet.");
    try {
      await connectAsync({ connector: c, chainId: 4663 });
      dialog.current?.close();
      notice("Wallet connected");
    } catch (e) {
      setWalletErr(errMsg(e));
    }
  }

  if (page === "admin") {
    return <Admin />;
  }

  return (
    <div className="appShell">
      <header className={[headerHidden ? "headerHidden" : "", headerScrolled ? "headerScrolled" : ""].join(" ").trim() || undefined}>
        <div className="wrap nav">
          <a href="#explore" className="brand">
            <img src="/ppp-logo.png" alt="PPP" className="brandLogo" width={36} height={36} />
            PPP
          </a>
          <HeaderNav className="navCapsule" active={active} items={navItems} />
          <button className="btn primary wallet" onClick={connect} disabled={walletAuth.privyEnabled && !walletAuth.ready}>
            <Wallet size={16} />
            {isConnected && address ? (
              <>
                <span className="walletAddr">{shortAddr(address)}</span>
                <span className={"walletChain" + (chainId === 4663 ? "" : " wrong")}>
                  {chainId === 4663 ? "Robinhood" : "Wrong chain"}
                </span>
              </>
            ) : (
              "Connect wallet"
            )}
          </button>
        </div>
      </header>
      <main className="wrap flex-1">
        {page === "coin" ? (
          previewDetail && previewLive ? (
            <CoinDetail coin={previewDetail} ethUsd={ethUsd} />
          ) : isLoading ? (
            <>
              {back}
              <div className="panel">Loading coin from Robinhood Chain…</div>
            </>
          ) : (
            <PreviewUnavailable live={coins.length > 0} />
          )
        ) : page === "token" ? (
          tokenCoin ? (
            <Token c={tokenCoin} connect={connect} />
          ) : (
            <>
              {back}
              <div className="panel">
                {isLoading
                  ? "Loading coin…"
                  : !isAddress(key || "")
                    ? "That address isn't valid."
                    : "That coin isn't on PPP."}
              </div>
            </>
          )
        ) : page === "launch" ? (
          <Launch connect={connect} />
        ) : page === "how" || page === "how-it-works" ? (
          <HowItWorks coins={coins} />
        ) : page === "profile" || page === "fees" ? (
          <Dashboard tab={tab} connect={connect} coins={coins} />
        ) : (
          <Home
            rules={rules}
            coins={coins}
            ethUsd={ethUsd}
            loading={isLoading}
            error={error ? errMsg(error) : undefined}
          />
        )}
      </main>
      <footer className="siteFooter">
        <div className="wrap footerGrid">
          <div className="footerBrandCol">
            <a href="#explore" className="footerBrand">
              <img src="/ppp-logo.png" alt="" width={28} height={28} />
              <b>PPP</b>
            </a>
            <p>
              Player Pump Player. Fair memecoin launches on Robinhood Chain with locked liquidity and PPP Exit, a 30 day exit for every bag.
            </p>
            <div className="footerPills">
              <span>Chain 4663</span>
              <span>Uniswap v4</span>
              <span>PPP Exit · 30 day exit</span>
            </div>
          </div>
          <div className="footerCol">
            <h2>App</h2>
            <a href="#explore">Explore</a>
            <a href="#launch">Launch a coin</a>
            <a href="#how">How it works</a>
            <a href="#fees">Creator fees</a>
          </div>
          <div className="footerCol">
            <h2>Contracts</h2>
            <a href="https://robinhoodchain.blockscout.com" target="_blank" rel="noreferrer">
              Blockscout <ArrowUpRight size={13} />
            </a>
            <a
              href="https://robinhoodchain.blockscout.com/address/0x8366a39CC670B4001A1121B8F6A443A643e40951"
              target="_blank"
              rel="noreferrer"
            >
              Uniswap v4 pool <ArrowUpRight size={13} />
            </a>
            <a
              href="https://robinhoodchain.blockscout.com/address/0x78F3556b67E17Df817D51Ef5a990cDaF09E8d3A9"
              target="_blank"
              rel="noreferrer"
            >
              ETH price feed <ArrowUpRight size={13} />
            </a>
          </div>
          <div className="footerCol">
            <h2>Rules</h2>
            <p>1B supply, no owner</p>
            <p>Starts at $4,500</p>
            <p>Liquidity stays locked</p>
            <p>PPP Exit: sell 1/30 of your bag per day</p>
            <p>Every bag is out in 30 days</p>
            <p>Splitting wallets doesn't speed it up</p>
            <p>1% fee, split 50 / 30 / 20</p>
          </div>
        </div>
        <div className="wrap footerBar">
          <span>© 2026 PPP</span>
          <span>Robinhood Chain Mainnet (4663)</span>
        </div>
      </footer>
      <HeaderNav className="tabBar" active={active} items={mobileNavItems} icons />
      <dialog
        ref={dialog}
        onClick={(e) => {
          if (e.target === dialog.current) dialog.current.close();
        }}
      >
        <div className="stack panel">
          <div className="between modalHead">
            <h1>{modal}</h1>
            <button aria-label="Close" onClick={() => dialog.current?.close()}>
              <X />
            </button>
          </div>
          {modal === "Wallet" ? (
            <>
              {isConnected && address ? <AddressChip value={address} /> : <h2>Connect your wallet</h2>}
              <p>
                {walletAuth.privyEnabled
                  ? "Connect on Robinhood Chain. You sign every transaction yourself."
                  : "Connect MetaMask or another browser wallet on Robinhood Chain. You sign every transaction yourself."}
              </p>
              {isConnected && chainId !== 4663 && (
                <>
                  <p className="text-orange-400">Switch your wallet to Robinhood Chain.</p>
                  <button
                    className="btn"
                    onClick={() => switchChainAsync({ chainId: 4663 }).catch((e) => setWalletErr(errMsg(e)))}
                  >
                    Switch to Robinhood Chain
                  </button>
                </>
              )}
              {walletErr && <p className="text-orange-400">{walletErr}</p>}
              <button
                className="btn primary"
                disabled={connecting || (walletAuth.privyEnabled && !walletAuth.ready)}
                onClick={() => {
                  if (isConnected) {
                    void walletAuth.logout().then(() => {
                      dialog.current?.close();
                      notice("Wallet disconnected");
                    });
                  } else if (walletAuth.privyEnabled) {
                    dialog.current?.close();
                    walletAuth.login();
                  } else doConnect();
                }}
              >
                {isConnected ? "Disconnect wallet" : connecting ? "Connecting…" : "Connect wallet"}
              </button>
            </>
          ) : null}
        </div>
      </dialog>
      {msg && (
        <div className="toast" role="status">
          {msg}
        </div>
      )}
    </div>
  );
}
