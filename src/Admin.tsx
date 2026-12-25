import { useCallback, useEffect, useMemo, useState } from "react";
import {
  AlertTriangle,
  ArrowLeft,
  ArrowUpRight,
  CheckCircle2,
  Clock3,
  Flame,
  Lock,
  RefreshCw,
  Search,
  ShieldAlert,
  Wallet,
} from "lucide-react";
import { formatEther, formatUnits, isAddress, parseEther, parseUnits, type Address, type Hex } from "viem";
import {
  FACTORY_ADDRESS,
  FEE_VAULT_ADDRESS,
  HOOK_ADDRESS,
  IS_CONFIGURED,
  QUOTER,
  explorerAddress,
  explorerTx,
  factoryAbi,
  feeVaultAbi,
} from "./lib/contracts";
import { useCoins } from "./lib/data";
import { fmtEth, fmtTok, hms, imageSrc, shortAddr, shortUsd, toNum } from "./lib/format";
import { ROBINHOOD_CHAIN_ID, useWallet } from "./lib/useWallet";
import { ADMIN_ADDRESS_OVERRIDE, getDevMockMode } from "./lib/adminConfig";
import {
  DEAD_ADDRESS,
  ZERO_ADDRESS,
  adminErrMsg,
  applySlippage,
  estimateHolderCount,
  quoteV4Buy,
  useAdminVault,
  useVaultTreasury,
  type AdminCoinRow,
  type AdminVaultSnapshot,
} from "./lib/adminData";
import "./admin.css";

type TxStatus = {
  state: "idle" | "pending" | "success" | "error";
  hash?: Hex;
  message?: string;
};

type QuoteState = {
  loading: boolean;
  amountOut?: bigint;
  error?: string;
  updatedAt?: number;
};

type DevMockBundle = {
  mode: "authorized" | "not-authorized" | "undeployed";
  address: Address;
  vault: AdminVaultSnapshot | undefined;
  coins: AdminCoinRow[];
  ethUsd: number;
};

const SLIPPAGE_PRESETS = [
  { label: "0.5%", bps: 50 },
  { label: "1%", bps: 100 },
  { label: "2%", bps: 200 },
  { label: "5%", bps: 500 },
] as const;

function parseSlippageBps(input: string, fallback: number): number {
  const n = Number(input.trim());
  if (!Number.isFinite(n) || n < 0 || n > 50) return fallback;
  return Math.round(n * 100);
}

function formatDateTime(unixSec: number): string {
  if (!unixSec) return "—";
  return new Date(unixSec * 1000).toLocaleString(undefined, {
    month: "short",
    day: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });
}

function ethUsdText(wei: bigint | undefined, ethUsd: number): string {
  if (wei === undefined || !ethUsd) return "—";
  return shortUsd(toNum(wei) * ethUsd);
}

function taxSummary(bps: number, mode: number): string {
  if (!bps || mode === 0) return "1% total";
  const pct = (bps / 100).toFixed(bps % 100 === 0 ? 0 : 1);
  return `${pct}% ${mode === 2 ? "burn" : "creator"}`;
}

function TxNotice({ tx }: { tx: TxStatus }) {
  if (tx.state === "idle") return null;
  const cls =
    tx.state === "success"
      ? "adm-tx adm-tx-success"
      : tx.state === "error"
        ? "adm-tx adm-tx-error"
        : "adm-tx adm-tx-pending";
  return (
    <div className={cls} role={tx.state === "error" ? "alert" : "status"}>
      <span>{tx.message}</span>
      {tx.hash && (
        <a href={explorerTx(tx.hash)} target="_blank" rel="noreferrer">
          View tx <ArrowUpRight size={12} />
        </a>
      )}
    </div>
  );
}

function CoinAvatar({ symbol, uri }: { symbol: string; uri: string }) {
  const src = imageSrc(uri);
  const [failed, setFailed] = useState(false);
  if (symbol.toUpperCase() === "PPP") {
    return (
      <span className="adm-coin-avatar" style={{ background: "#0d0f0e", borderColor: "#0d0f0e" }}>
        <img src="/ppp-logo.png" alt="PPP" style={{ objectFit: "contain" }} />
      </span>
    );
  }
  if (src && !failed) {
    return (
      <span className="adm-coin-avatar">
        <img src={src} alt="" referrerPolicy="no-referrer" onError={() => setFailed(true)} />
      </span>
    );
  }
  return <span className="adm-coin-avatar">{(symbol || "?").slice(0, 3).toUpperCase()}</span>;
}

export default function Admin() {
  const wallet = useWallet();
  const [nowSec, setNowSec] = useState(() => Math.floor(Date.now() / 1000));
  const [devMock, setDevMock] = useState<DevMockBundle | null>(null);

  // Add robots noindex and page title strictly while /#admin is mounted.
  useEffect(() => {
    const prevTitle = document.title;
    document.title = "Treasury Admin — PPP";
    let meta = document.querySelector('meta[name="robots"]') as HTMLMetaElement | null;
    const created = !meta;
    const prevContent = meta?.content ?? "";
    if (!meta) {
      meta = document.createElement("meta");
      meta.name = "robots";
      document.head.appendChild(meta);
    }
    meta.content = "noindex, nofollow";
    return () => {
      document.title = prevTitle;
      if (created) meta?.remove();
      else if (meta) meta.content = prevContent;
    };
  }, []);

  // Tick once per second for the live 24h pump countdown.
  useEffect(() => {
    const id = window.setInterval(() => setNowSec(Math.floor(Date.now() / 1000)), 1000);
    return () => window.clearInterval(id);
  }, []);

  // Dev-only mock loader. import.meta.env.DEV is statically false in vite build,
  // so Rollup eliminates this entire branch and adminMock.ts from production bundles.
  useEffect(() => {
    if (!import.meta.env.DEV) return;
    const mode = getDevMockMode();
    if (!mode) {
      setDevMock(null);
      return;
    }
    let cancelled = false;
    void import("./lib/adminMock").then((m) => {
      if (cancelled) return;
      const ts = Math.floor(Date.now() / 1000);
      if (mode === "not-authorized") {
        setDevMock({
          mode,
          address: m.MOCK_OTHER_ADDRESS,
          vault: undefined,
          coins: [],
          ethUsd: m.MOCK_ETH_USD,
        });
      } else if (mode === "undeployed") {
        setDevMock({
          mode,
          address: m.MOCK_TREASURY_ADDRESS,
          vault: undefined,
          coins: [],
          ethUsd: 0,
        });
      } else {
        setDevMock({
          mode,
          address: m.MOCK_TREASURY_ADDRESS,
          vault: m.makeMockVault(ts, false),
          coins: m.MOCK_COINS,
          ethUsd: m.MOCK_ETH_USD,
        });
      }
    });
    return () => {
      cancelled = true;
    };
  }, []);

  const mockActive = Boolean(import.meta.env.DEV && devMock);
  const effectiveAddress = mockActive ? devMock?.address : wallet.address;
  const effectiveConnected = mockActive ? true : wallet.isConnected;
  const effectiveChainId = mockActive ? ROBINHOOD_CHAIN_ID : wallet.chainId;
  const effectiveCorrectChain = mockActive ? true : wallet.isCorrectChain;
  const contractsDeployed = mockActive ? devMock?.mode === "authorized" : IS_CONFIGURED;

  // Read treasury() onchain for the UI gate when contracts are deployed.
  const treasuryQuery = useVaultTreasury(
    wallet.publicClient,
    !mockActive && IS_CONFIGURED && Boolean(FEE_VAULT_ADDRESS),
  );

  const onchainTreasury = mockActive ? devMock?.vault?.treasury : treasuryQuery.data;

  // IMPORTANT: This UI gate is strictly cosmetic so non-treasury visitors do not
  // see internal controls. Real access control is enforced onchain in PPPFeeVault.sol
  // (if (msg.sender != treasury) revert OnlyTreasury();).
  const expectedAdmin = ADMIN_ADDRESS_OVERRIDE ?? onchainTreasury;
  const overrideDiffersFromTreasury = Boolean(
    ADMIN_ADDRESS_OVERRIDE &&
      onchainTreasury &&
      ADMIN_ADDRESS_OVERRIDE.toLowerCase() !== onchainTreasury.toLowerCase(),
  );

  const isAuthorized = useMemo(() => {
    if (mockActive && devMock) return devMock.mode !== "not-authorized";
    if (!effectiveConnected || !effectiveAddress) return false;
    if (!expectedAdmin) return false;
    return effectiveAddress.toLowerCase() === expectedAdmin.toLowerCase();
  }, [devMock, effectiveAddress, effectiveConnected, expectedAdmin, mockActive]);

  const vaultQuery = useAdminVault(
    wallet.publicClient,
    !mockActive && isAuthorized && IS_CONFIGURED,
  );
  const coinsQuery = useCoins();

  const vault = mockActive ? devMock?.vault : vaultQuery.data;
  const ethUsd = mockActive ? (devMock?.ethUsd ?? 0) : coinsQuery.ethUsd;

  // Optional best-effort holder counts for live launched coins.
  const [holderMap, setHolderMap] = useState<Record<string, number | null>>({});
  useEffect(() => {
    if (mockActive || !isAuthorized || !IS_CONFIGURED || !wallet.publicClient) return;
    if (!coinsQuery.coins.length) return;
    let cancelled = false;
    const sample = coinsQuery.coins.slice(0, 20);
    void Promise.all(
      sample.map(async (c) => {
        const key = c.address.toLowerCase();
        if (key in holderMap) return;
        const count = await estimateHolderCount(wallet.publicClient!, c.address, c.blockNumber);
        if (!cancelled) {
          setHolderMap((prev) => ({ ...prev, [key]: count }));
        }
      }),
    );
    return () => {
      cancelled = true;
    };
  }, [coinsQuery.coins, holderMap, isAuthorized, mockActive, wallet.publicClient]);

  const candidates: AdminCoinRow[] = useMemo(() => {
    if (mockActive && devMock) return devMock.coins;
    return coinsQuery.coins.map((c) => ({
      address: c.address,
      name: c.name,
      symbol: c.symbol,
      metadataURI: c.metadataURI,
      mcapUsd: c.mcapUsd,
      vol24hUsd: c.vol24hUsd,
      change24h: c.change24h,
      holders: holderMap[c.address.toLowerCase()] ?? null,
      creatorTaxBps: c.creatorTaxBps,
      taxMode: c.taxMode,
      launchedAt: c.launchedAt,
    }));
  }, [coinsQuery.coins, devMock, holderMap, mockActive]);

  // Candidate filtering / sorting
  const [search, setSearch] = useState("");
  const [sortBy, setSortBy] = useState<"volume" | "mcap" | "holders" | "newest">("volume");

  const visibleCandidates = useMemo(() => {
    const q = search.trim().toLowerCase();
    const filtered = q
      ? candidates.filter(
          (c) =>
            c.name.toLowerCase().includes(q) ||
            c.symbol.toLowerCase().includes(q) ||
            c.address.toLowerCase().includes(q),
        )
      : candidates;
    return [...filtered].sort((a, b) => {
      if (sortBy === "mcap") return b.mcapUsd - a.mcapUsd;
      if (sortBy === "holders") return (b.holders ?? -1) - (a.holders ?? -1);
      if (sortBy === "newest") return b.launchedAt - a.launchedAt;
      return b.vol24hUsd - a.vol24hUsd;
    });
  }, [candidates, search, sortBy]);

  // Daily pump winner form state
  const [winnerInput, setWinnerInput] = useState("");
  const [pumpSlippageInput, setPumpSlippageInput] = useState("2");
  const [pumpMinOverride, setPumpMinOverride] = useState("");
  const [pumpQuote, setPumpQuote] = useState<QuoteState>({ loading: false });
  const [pumpTx, setPumpTx] = useState<TxStatus>({ state: "idle" });
  const [winnerIsLaunched, setWinnerIsLaunched] = useState<boolean | null>(null);

  // Treasury withdraw form state
  const [withdrawTo, setWithdrawTo] = useState("");
  const [withdrawAmount, setWithdrawAmount] = useState("");
  const [withdrawAllTx, setWithdrawAllTx] = useState<TxStatus>({ state: "idle" });
  const [withdrawCustomTx, setWithdrawCustomTx] = useState<TxStatus>({ state: "idle" });

  // Buy & Burn / setPppToken form state
  const [pppInput, setPppInput] = useState("");
  const [setPppTx, setSetPppTx] = useState<TxStatus>({ state: "idle" });
  const [burnSlippageInput, setBurnSlippageInput] = useState("2");
  const [burnMinOverride, setBurnMinOverride] = useState("");
  const [burnQuote, setBurnQuote] = useState<QuoteState>({ loading: false });
  const [burnTx, setBurnTx] = useState<TxStatus>({ state: "idle" });

  // Default custom withdraw recipient to connected wallet once available.
  useEffect(() => {
    if (!withdrawTo && effectiveAddress) setWithdrawTo(effectiveAddress);
  }, [effectiveAddress, withdrawTo]);

  // Check onchain isLaunchedToken for winner address input.
  const trimmedWinner = winnerInput.trim();
  const validWinnerAddr = isAddress(trimmedWinner) && trimmedWinner.toLowerCase() !== ZERO_ADDRESS.toLowerCase();
  useEffect(() => {
    if (!validWinnerAddr || !contractsDeployed || mockActive || !wallet.publicClient || !FACTORY_ADDRESS) {
      setWinnerIsLaunched(null);
      return;
    }
    let cancelled = false;
    void wallet.publicClient
      .readContract({
        address: FACTORY_ADDRESS,
        abi: factoryAbi as never,
        functionName: "isLaunchedToken",
        args: [trimmedWinner as Address],
      } as never)
      .then((res) => {
        if (!cancelled) setWinnerIsLaunched(Boolean(res));
      })
      .catch(() => {
        if (!cancelled) setWinnerIsLaunched(null);
      });
    return () => {
      cancelled = true;
    };
  }, [contractsDeployed, mockActive, trimmedWinner, validWinnerAddr, wallet.publicClient]);

  const pumpSlippageBps = parseSlippageBps(pumpSlippageInput, 200);
  const burnSlippageBps = parseSlippageBps(burnSlippageInput, 200);

  const runPumpQuote = useCallback(async () => {
    if (!validWinnerAddr) {
      setPumpQuote({ loading: false, error: "Select or enter a valid token address first." });
      return;
    }
    if (mockActive) {
      const pot = vault?.dailyPumpPot ?? 0n;
      const simulated = pot > 0n ? pot * 3_480_000n : 0n;
      setPumpQuote({ loading: false, amountOut: simulated, updatedAt: Date.now() });
      return;
    }
    if (!wallet.publicClient || !contractsDeployed) {
      setPumpQuote({ loading: false, error: "Contracts are not deployed yet." });
      return;
    }
    const pot = vault?.dailyPumpPot ?? 0n;
    if (pot <= 0n) {
      setPumpQuote({ loading: false, error: "Daily Pump Pot is currently 0 ETH." });
      return;
    }
    setPumpQuote({ loading: true });
    try {
      const out = await quoteV4Buy(wallet.publicClient, trimmedWinner as Address, pot);
      setPumpQuote({ loading: false, amountOut: out, updatedAt: Date.now() });
    } catch (e) {
      setPumpQuote({ loading: false, error: adminErrMsg(e) });
    }
  }, [contractsDeployed, mockActive, trimmedWinner, validWinnerAddr, vault?.dailyPumpPot, wallet.publicClient]);

  const pppTokenSet = Boolean(vault?.pppToken && vault.pppToken.toLowerCase() !== ZERO_ADDRESS.toLowerCase());

  const runBurnQuote = useCallback(async () => {
    if (!pppTokenSet || !vault?.pppToken) {
      setBurnQuote({ loading: false, error: "Set the flagship $PPP token first." });
      return;
    }
    if (mockActive) {
      const pot = vault.pppBuyBurnPot;
      const simulated = pot > 0n ? pot * 1_950_000n : 0n;
      setBurnQuote({ loading: false, amountOut: simulated, updatedAt: Date.now() });
      return;
    }
    if (!wallet.publicClient || !contractsDeployed) {
      setBurnQuote({ loading: false, error: "Contracts are not deployed yet." });
      return;
    }
    if (vault.pppBuyBurnPot <= 0n) {
      setBurnQuote({ loading: false, error: "Buy & Burn bucket is currently 0 ETH." });
      return;
    }
    setBurnQuote({ loading: true });
    try {
      const out = await quoteV4Buy(wallet.publicClient, vault.pppToken, vault.pppBuyBurnPot);
      setBurnQuote({ loading: false, amountOut: out, updatedAt: Date.now() });
    } catch (e) {
      setBurnQuote({ loading: false, error: adminErrMsg(e) });
    }
  }, [contractsDeployed, mockActive, pppTokenSet, vault?.pppBuyBurnPot, vault?.pppToken, wallet.publicClient]);

  // Clear stale quotes when winner changes.
  useEffect(() => {
    setPumpQuote({ loading: false });
    setPumpMinOverride("");
  }, [trimmedWinner]);

  const computedPumpMinOut = useMemo(() => {
    const manual = pumpMinOverride.trim().replace(/,/g, "");
    if (manual) {
      try {
        return parseUnits(manual, 18);
      } catch {
        return undefined;
      }
    }
    if (pumpQuote.amountOut === undefined) return undefined;
    return applySlippage(pumpQuote.amountOut, pumpSlippageBps);
  }, [pumpMinOverride, pumpQuote.amountOut, pumpSlippageBps]);

  const computedBurnMinOut = useMemo(() => {
    const manual = burnMinOverride.trim().replace(/,/g, "");
    if (manual) {
      try {
        return parseUnits(manual, 18);
      } catch {
        return undefined;
      }
    }
    if (burnQuote.amountOut === undefined) return undefined;
    return applySlippage(burnQuote.amountOut, burnSlippageBps);
  }, [burnMinOverride, burnQuote.amountOut, burnSlippageBps]);

  const refreshAll = useCallback(async () => {
    if (mockActive) return;
    await Promise.all([vaultQuery.refetch(), coinsQuery.refetch(), treasuryQuery.refetch()]);
  }, [coinsQuery, mockActive, treasuryQuery, vaultQuery]);

  // Transaction runner for PPPFeeVault calls
  const submitVaultTx = useCallback(
    async (
      setTx: (s: TxStatus) => void,
      functionName: string,
      args: unknown[],
      pendingMsg: string,
      successMsg: string,
    ) => {
      if (mockActive) {
        setTx({ state: "error", message: "Dev preview mode — transactions are disabled." });
        return;
      }
      if (!contractsDeployed || !FEE_VAULT_ADDRESS) {
        setTx({ state: "error", message: "Contracts are not deployed yet." });
        return;
      }
      if (!wallet.walletClient || !wallet.publicClient || !wallet.address) {
        setTx({ state: "error", message: "Connect the treasury wallet first." });
        return;
      }
      if (!wallet.isCorrectChain) {
        setTx({ state: "error", message: "Switch your wallet to Robinhood Chain (4663)." });
        return;
      }
      setTx({ state: "pending", message: pendingMsg });
      try {
        const sim = await wallet.publicClient.simulateContract({
          address: FEE_VAULT_ADDRESS,
          abi: feeVaultAbi as never,
          functionName: functionName as never,
          args: args as never,
          account: wallet.address,
        } as never);
        const hash = await wallet.walletClient.writeContract(sim.request as never);
        setTx({ state: "pending", hash, message: "Waiting for confirmation…" });
        const receipt = await wallet.publicClient.waitForTransactionReceipt({ hash });
        if (receipt.status === "success") {
          setTx({ state: "success", hash, message: successMsg });
          await refreshAll();
        } else {
          setTx({ state: "error", hash, message: "Transaction reverted onchain." });
        }
      } catch (e) {
        setTx({ state: "error", message: adminErrMsg(e) });
      }
    },
    [contractsDeployed, mockActive, refreshAll, wallet],
  );

  // Timer math
  const nextPumpSec = vault ? Number(vault.nextPumpTime) : 0;
  const remainingSec = nextPumpSec ? Math.max(0, nextPumpSec - nowSec) : 0;
  const timerReady = Boolean(contractsDeployed && vault && nextPumpSec > 0 && nowSec >= nextPumpSec);

  const selectedCandidate = useMemo(
    () => candidates.find((c) => c.address.toLowerCase() === trimmedWinner.toLowerCase()),
    [candidates, trimmedWinner],
  );

  // Withdraw custom validation
  const customToTrimmed = withdrawTo.trim();
  const customToValid = isAddress(customToTrimmed) && customToTrimmed.toLowerCase() !== ZERO_ADDRESS.toLowerCase();
  const customAmountWei = useMemo(() => {
    const t = withdrawAmount.trim().replace(/,/g, "");
    if (!t || !/^\d*\.?\d*$/.test(t) || t === ".") return undefined;
    try {
      return parseEther(t);
    } catch {
      return undefined;
    }
  }, [withdrawAmount]);
  const customAmountValid =
    customAmountWei !== undefined &&
    customAmountWei > 0n &&
    vault !== undefined &&
    customAmountWei <= vault.treasuryBalance;

  const canWrite = contractsDeployed && effectiveCorrectChain && !mockActive;

  const pumpDisabledReason = !contractsDeployed
    ? "Contracts are not deployed yet."
    : !effectiveCorrectChain
      ? "Switch to Robinhood Chain (4663)."
      : !vault
        ? "Loading vault state…"
        : !timerReady
          ? `Locked until the 24-hour timer hits 00:00:00 (${hms(remainingSec)} left).`
          : vault.dailyPumpPot <= 0n
            ? "Community Pump Pot is empty (0 ETH)."
            : !validWinnerAddr
              ? "Select a coin or enter a valid token address."
              : winnerIsLaunched === false
                ? "Address is not a token launched via PPPFactory."
                : computedPumpMinOut === undefined
                  ? "Get a quote or enter minTokensOut first."
                  : mockActive
                    ? "Preview mode — transactions disabled."
                    : "";

  const burnDisabledReason = !contractsDeployed
    ? "Contracts are not deployed yet."
    : !effectiveCorrectChain
      ? "Switch to Robinhood Chain (4663)."
      : !vault
        ? "Loading vault state…"
        : !pppTokenSet
          ? "Set the flagship $PPP token first."
          : vault.pppBuyBurnPot <= 0n
            ? "Buy & Burn bucket is empty (0 ETH)."
            : computedBurnMinOut === undefined
              ? "Get a quote or enter minTokensOut first."
              : mockActive
                ? "Preview mode — transactions disabled."
                : "";

  const trackedProtocolEth = vault
    ? vault.treasuryBalance +
      vault.pppBuyBurnPot +
      vault.dailyPumpPot +
      vault.totalPppEthBurned +
      vault.totalDailyPumpEth
    : undefined;

  const lastWinnerRow = vault?.lastPumpWinner
    ? candidates.find((c) => c.address.toLowerCase() === vault.lastPumpWinner.toLowerCase())
    : undefined;

  const header = (
    <header className="adm-header">
      <div className="adm-container adm-header-inner">
        <div className="adm-brand">
          <img src="/ppp-logo.png" alt="PPP" width={30} height={30} />
          <span className="adm-brand-name">PPP</span>
          <span className="adm-badge">Treasury admin</span>
          {mockActive && <span className="adm-badge adm-badge-warn">Dev preview</span>}
        </div>
        <div className="adm-header-actions">
          <a href="#explore" className="adm-btn adm-btn-sm adm-btn-ghost">
            <ArrowLeft size={14} /> Back to site
          </a>
          {effectiveConnected && effectiveAddress ? (
            <button
              type="button"
              className="adm-wallet-btn"
              onClick={() => {
                if (!mockActive) void wallet.disconnect();
              }}
              title={mockActive ? "Dev preview wallet" : "Disconnect wallet"}
            >
              <span className={"adm-chain-dot" + (effectiveCorrectChain ? "" : " wrong")} />
              <span>{shortAddr(effectiveAddress)}</span>
            </button>
          ) : (
            <button
              type="button"
              className="adm-btn adm-btn-primary adm-btn-sm"
              onClick={() => void wallet.connect()}
              disabled={wallet.connecting}
            >
              <Wallet size={14} />
              {wallet.connecting ? "Connecting…" : "Connect wallet"}
            </button>
          )}
        </div>
      </div>
    </header>
  );

  // GATE SCREENS (do not expose vault stats or controls to non-treasury wallets)
  if (!effectiveConnected) {
    return (
      <div className="adm-root">
        {header}
        <div className="adm-gate-wrap">
          <div className="adm-gate-card">
            <div className="adm-gate-icon">
              <Lock size={19} />
            </div>
            <h1>Treasury access only</h1>
            <p>
              Connect the PPP treasury wallet to manage the 24-hour Community Pump, claim protocol
              fees, and run $PPP Buy &amp; Burn. Every action is enforced onchain by{" "}
              <code>PPPFeeVault</code>.
            </p>
            {!IS_CONFIGURED && (
              <div className="adm-gate-meta">
                <strong>Contracts not deployed yet</strong>
                <span>
                  Set <code>VITE_PPP_FACTORY_ADDRESS</code>, <code>VITE_PPP_HOOK_ADDRESS</code>, and{" "}
                  <code>VITE_PPP_FEE_VAULT_ADDRESS</code> once deployed on Robinhood Chain (4663).
                </span>
              </div>
            )}
            {wallet.error && <p className="adm-hint adm-hint-err">{wallet.error}</p>}
            <div className="adm-gate-actions">
              <button
                type="button"
                className="adm-btn adm-btn-primary"
                onClick={() => void wallet.connect()}
                disabled={wallet.connecting}
              >
                <Wallet size={15} />
                {wallet.connecting ? "Connecting…" : "Connect wallet"}
              </button>
              <a href="#explore" className="adm-btn">
                Return to PPP
              </a>
            </div>
          </div>
        </div>
      </div>
    );
  }

  // Loading onchain treasury() before deciding gate
  if (!mockActive && IS_CONFIGURED && !ADMIN_ADDRESS_OVERRIDE && treasuryQuery.isLoading) {
    return (
      <div className="adm-root">
        {header}
        <div className="adm-gate-wrap">
          <div className="adm-gate-card">
            <div className="adm-gate-icon">
              <RefreshCw size={18} className="adm-spin" />
            </div>
            <h1>Checking treasury wallet</h1>
            <p>Reading the configured treasury address from PPPFeeVault on Robinhood Chain (4663).</p>
          </div>
        </div>
      </div>
    );
  }

  // Fail closed if treasury() read fails and no override exists
  if (!mockActive && IS_CONFIGURED && !ADMIN_ADDRESS_OVERRIDE && treasuryQuery.isError) {
    return (
      <div className="adm-root">
        {header}
        <div className="adm-gate-wrap">
          <div className="adm-gate-card">
            <div className="adm-gate-icon">
              <AlertTriangle size={19} />
            </div>
            <h1>Could not verify treasury</h1>
            <p>
              Failed to read <code>treasury()</code> from <code>PPPFeeVault</code>. Check the RPC
              connection and try again.
            </p>
            <div className="adm-gate-actions">
              <button
                type="button"
                className="adm-btn adm-btn-primary"
                onClick={() => void treasuryQuery.refetch()}
              >
                Retry
              </button>
              <a href="#explore" className="adm-btn">
                Return to PPP
              </a>
            </div>
          </div>
        </div>
      </div>
    );
  }

  if (!isAuthorized) {
    return (
      <div className="adm-root">
        {header}
        <div className="adm-gate-wrap">
          <div className="adm-gate-card">
            <div className="adm-gate-icon">
              <ShieldAlert size={19} />
            </div>
            <h1>Not authorized</h1>
            <p>
              This dashboard is restricted to the PPP treasury wallet. The connected account does
              not match the authorized address.
            </p>
            <div className="adm-gate-meta">
              <span>Connected: {shortAddr(effectiveAddress)}</span>
              {!IS_CONFIGURED && !ADMIN_ADDRESS_OVERRIDE && !mockActive && (
                <span>Contracts are not deployed yet and no VITE_ADMIN_ADDRESS override is set.</span>
              )}
            </div>
            <div className="adm-gate-actions">
              {!mockActive && (
                <button type="button" className="adm-btn" onClick={() => void wallet.disconnect()}>
                  Disconnect wallet
                </button>
              )}
              <a href="#explore" className="adm-btn adm-btn-primary">
                Back to PPP
              </a>
            </div>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="adm-root">
      {header}

      <main className="adm-container adm-main">
        <div className="adm-title-row">
          <div>
            <h1>Treasury dashboard</h1>
            <p className="adm-subtitle">
              Track protocol balances, pick the daily 24-hour Community Pump winner, withdraw the
              treasury share, and buy &amp; burn flagship $PPP.
            </p>
          </div>
          <button
            type="button"
            className="adm-btn adm-btn-sm"
            onClick={() => void refreshAll()}
            disabled={vaultQuery.isFetching || coinsQuery.isFetching || mockActive}
          >
            <RefreshCw size={13} className={vaultQuery.isFetching ? "adm-spin" : undefined} />
            Refresh data
          </button>
        </div>

        {/* Status banners */}
        {!contractsDeployed && (
          <div className="adm-banner adm-banner-warn" role="status">
            <div className="adm-banner-body">
              <AlertTriangle size={17} />
              <div>
                <span className="adm-banner-title">Contracts not deployed yet</span>
                <span className="adm-banner-text">
                  The vault, hook, and factory addresses are empty or placeholders. All onchain
                  actions stay disabled until Robinhood Chain (4663) contract addresses are added to
                  the environment and rebuilt.
                </span>
              </div>
            </div>
          </div>
        )}

        {mockActive && devMock?.mode === "authorized" && (
          <div className="adm-banner adm-banner-warn" role="status">
            <div className="adm-banner-body">
              <AlertTriangle size={17} />
              <div>
                <span className="adm-banner-title">Dev preview data</span>
                <span className="adm-banner-text">
                  Showing sample balances and coins for local visual testing. This mode is stripped
                  from production builds, and transactions cannot be sent.
                </span>
              </div>
            </div>
          </div>
        )}

        {effectiveConnected && !effectiveCorrectChain && (
          <div className="adm-banner adm-banner-warn" role="alert">
            <div className="adm-banner-body">
              <AlertTriangle size={17} />
              <div>
                <span className="adm-banner-title">Wrong network (chain {effectiveChainId ?? "?"})</span>
                <span className="adm-banner-text">
                  Switch your wallet to Robinhood Chain Mainnet (4663) before sending transactions.
                </span>
              </div>
            </div>
            <button
              type="button"
              className="adm-btn adm-btn-sm adm-btn-primary"
              onClick={() => void wallet.switchToRobinhood()}
            >
              Switch to 4663
            </button>
          </div>
        )}

        {overrideDiffersFromTreasury && (
          <div className="adm-banner adm-banner-warn" role="status">
            <div className="adm-banner-body">
              <ShieldAlert size={17} />
              <div>
                <span className="adm-banner-title">Viewing via VITE_ADMIN_ADDRESS override</span>
                <span className="adm-banner-text">
                  This wallet does not match the onchain treasury ({shortAddr(onchainTreasury)}).
                  The UI gate is cosmetic; PPPFeeVault will revert any write from another address.
                </span>
              </div>
            </div>
          </div>
        )}

        {vaultQuery.isError && contractsDeployed && !mockActive && (
          <div className="adm-banner adm-banner-err" role="alert">
            <div className="adm-banner-body">
              <AlertTriangle size={17} />
              <div>
                <span className="adm-banner-title">Failed to load vault state</span>
                <span className="adm-banner-text">{adminErrMsg(vaultQuery.error)}</span>
              </div>
            </div>
            <button type="button" className="adm-btn adm-btn-sm" onClick={() => void vaultQuery.refetch()}>
              Retry
            </button>
          </div>
        )}

        {/* 1. STATS */}
        <section aria-label="Protocol stats">
          <div className="adm-stats-grid">
            <div className="adm-stat">
              <div className="adm-stat-label">
                <span>Treasury balance</span>
                <span className="adm-stat-split">50% share</span>
              </div>
              <div className="adm-stat-value">
                {vault ? `${fmtEth(vault.treasuryBalance, 4)} ETH` : "—"}
              </div>
              <div className="adm-stat-sub">
                {vault
                  ? `${ethUsdText(vault.treasuryBalance, ethUsd)} · Withdrawable by treasury`
                  : "Waiting for vault deployment"}
              </div>
            </div>

            <div className="adm-stat">
              <div className="adm-stat-label">
                <span>Buy &amp; Burn bucket</span>
                <span className="adm-stat-split">30% share</span>
              </div>
              <div className="adm-stat-value">
                {vault ? `${fmtEth(vault.pppBuyBurnPot, 4)} ETH` : "—"}
              </div>
              <div className="adm-stat-sub">
                {vault
                  ? `${ethUsdText(vault.pppBuyBurnPot, ethUsd)} · Locked to $PPP buy & burn`
                  : "Locked onchain, cannot withdraw"}
              </div>
            </div>

            <div className="adm-stat">
              <div className="adm-stat-label">
                <span>Community Pump Pot</span>
                <span className="adm-stat-split">20% share</span>
              </div>
              <div className="adm-stat-value">
                {vault ? `${fmtEth(vault.dailyPumpPot, 4)} ETH` : "—"}
              </div>
              <div className="adm-stat-sub">
                {vault
                  ? `${ethUsdText(vault.dailyPumpPot, ethUsd)} · Locked to 24h pump`
                  : "Locked onchain, cannot withdraw"}
              </div>
            </div>

            <div className="adm-stat">
              <div className="adm-stat-label">
                <span>Total PPP burned</span>
              </div>
              <div className="adm-stat-value">
                {vault ? fmtTok(vault.totalPppTokensBurned, 2) : "—"}
              </div>
              <div className="adm-stat-sub">
                {vault
                  ? `${fmtEth(vault.totalPppEthBurned, 4)} ETH spent buying & burning`
                  : "Tokens sent to 0x…dEaD"}
              </div>
            </div>

            <div className="adm-stat">
              <div className="adm-stat-label">
                <span>Coins launched</span>
              </div>
              <div className="adm-stat-value">
                {vault?.launchedCount !== undefined
                  ? vault.launchedCount.toString()
                  : contractsDeployed
                    ? String(candidates.length)
                    : "—"}
              </div>
              <div className="adm-stat-sub">
                {vault
                  ? `${fmtEth(trackedProtocolEth, 4)} ETH tracked in vault + burns`
                  : "Total from PPPFactory.launchedTokensCount()"}
              </div>
            </div>

            <div className="adm-stat">
              <div className="adm-stat-label">
                <span>Daily pumps completed</span>
              </div>
              <div className="adm-stat-value">{vault ? vault.pumpCount.toString() : "—"}</div>
              <div className="adm-stat-sub">
                {vault
                  ? `${fmtEth(vault.totalDailyPumpEth, 4)} ETH · ${fmtTok(vault.totalDailyPumpTokensBurned, 2)} tokens burned`
                  : "Creator pending (not withdrawable): —"}
              </div>
            </div>
          </div>

          <div className="adm-kv-strip" style={{ marginTop: 12 }}>
            <div className="adm-kv">
              <span>PPPFeeVault</span>
              {FEE_VAULT_ADDRESS ? (
                <a href={explorerAddress(FEE_VAULT_ADDRESS)} target="_blank" rel="noreferrer">
                  {shortAddr(FEE_VAULT_ADDRESS)} <ArrowUpRight size={11} />
                </a>
              ) : mockActive ? (
                <code>Dev preview</code>
              ) : (
                <code>Not deployed</code>
              )}
            </div>
            <div className="adm-kv">
              <span>PPPFactory</span>
              {(mockActive ? vault?.factory : FACTORY_ADDRESS) ? (
                <a
                  href={explorerAddress((mockActive ? vault?.factory : FACTORY_ADDRESS) as string)}
                  target="_blank"
                  rel="noreferrer"
                >
                  {shortAddr(mockActive ? vault?.factory : FACTORY_ADDRESS)} <ArrowUpRight size={11} />
                </a>
              ) : (
                <code>Not deployed</code>
              )}
            </div>
            <div className="adm-kv">
              <span>PPPHook</span>
              {(mockActive ? vault?.hook : HOOK_ADDRESS) ? (
                <a
                  href={explorerAddress((mockActive ? vault?.hook : HOOK_ADDRESS) as string)}
                  target="_blank"
                  rel="noreferrer"
                >
                  {shortAddr(mockActive ? vault?.hook : HOOK_ADDRESS)} <ArrowUpRight size={11} />
                </a>
              ) : (
                <code>Not deployed</code>
              )}
            </div>
            <div className="adm-kv">
              <span>Creator fees owed (locked)</span>
              <code>{vault ? `${fmtEth(vault.totalCreatorPending, 4)} ETH` : "—"}</code>
            </div>
          </div>
          <p className="adm-hint" style={{ marginTop: 8 }}>
            Note: <code>PPPFeeVault</code> tracks current withdrawable{" "}
            <code>treasuryBalance</code> rather than a cumulative lifetime treasury-earned counter.
            Check Blockscout <code>TreasuryFeesWithdrawn</code> events for historical withdrawals.
          </p>
        </section>

        {/* 2. 24H PUMP TIMER */}
        <section className="adm-card" aria-label="24h Pump timer">
          <div className="adm-card-head">
            <div>
              <h2>24-hour pump timer</h2>
              <p>Live countdown read from PPPFeeVault.nextPumpTime().</p>
            </div>
            {timerReady ? (
              <span className="adm-badge adm-badge-accent">Ready to execute</span>
            ) : contractsDeployed && vault ? (
              <span className="adm-badge">Counting down</span>
            ) : (
              <span className="adm-badge">Not deployed</span>
            )}
          </div>

          <div className="adm-timer-display">
            <div>
              <div className="adm-timer-digits">
                {contractsDeployed && vault ? (timerReady ? "00:00:00" : hms(remainingSec)) : "—"}
              </div>
              <div className="adm-hint" style={{ marginTop: 4 }}>
                {contractsDeployed && vault
                  ? timerReady
                    ? "The 24-hour window is open. Pick a winner below and run executeDailyPump."
                    : `Next pump unlocks ${formatDateTime(nextPumpSec)}`
                  : "Countdown begins automatically once PPPFeeVault is deployed."}
              </div>
            </div>
            <div className="adm-timer-meta">
              <span style={{ display: "inline-flex", alignItems: "center", gap: 5 }}>
                <Clock3 size={13} />
                Interval: {vault ? `${Number(vault.pumpInterval) / 3600} hours` : "24 hours"}
              </span>
              <span>
                Last winner:{" "}
                {vault && vault.lastPumpWinner.toLowerCase() !== ZERO_ADDRESS.toLowerCase() ? (
                  <a
                    className="adm-link"
                    href={explorerAddress(vault.lastPumpWinner)}
                    target="_blank"
                    rel="noreferrer"
                  >
                    {lastWinnerRow ? `$${lastWinnerRow.symbol}` : shortAddr(vault.lastPumpWinner)}
                  </a>
                ) : (
                  "None yet"
                )}
              </span>
              {vault && vault.lastPumpTime > 0n && (
                <span>
                  Last run: {formatDateTime(Number(vault.lastPumpTime))} ({fmtEth(vault.lastPumpEth, 4)} ETH,{" "}
                  {fmtTok(vault.lastPumpTokensBurned, 2)} burned)
                </span>
              )}
            </div>
          </div>

          <div className="adm-explainer">
            <strong>How the timer starts:</strong> There is no manual start or kick-off function in{" "}
            <code>PPPFeeVault.sol</code>. The first 24-hour countdown begins automatically at
            deployment (<code>nextPumpTime = block.timestamp + 24 hours</code>). Every successful call
            to <code>executeDailyPump(winningToken, minTokensOut)</code> resets{" "}
            <code>nextPumpTime</code> to 24 hours after that block.
          </div>
        </section>

        {/* 3. PICK WINNER */}
        <section className="adm-card" aria-label="Pick daily pump winner">
          <div className="adm-card-head">
            <div>
              <h2>Pick daily pump winner</h2>
              <p>Review active launches, choose one coin by hand, and execute the 20% pot buy &amp; burn.</p>
            </div>
            <span className="adm-badge">
              Pot: {vault ? `${fmtEth(vault.dailyPumpPot, 4)} ETH` : "—"}
            </span>
          </div>

          <div className="adm-explainer">
            <strong>How the winner is decided:</strong> Selection is strictly manual by the team — it
            is not random and no onchain oracle picks a coin. Review real 24-hour trading volume,
            holder growth, and whether an active community is pushing the project organically. Then
            pass the chosen coin into <code>executeDailyPump(winningToken, minTokensOut)</code>. The
            vault spends the full 20% <code>dailyPumpPot</code> on Uniswap v4 and sends every bought
            token straight to <code>{shortAddr(DEAD_ADDRESS)}</code>.
          </div>

          <div className="adm-toolbar">
            <div className="adm-search">
              <Search size={14} />
              <input
                type="search"
                className="adm-input"
                placeholder="Search launched coins by name, ticker, or 0x…"
                value={search}
                onChange={(e) => setSearch(e.target.value)}
              />
            </div>
            <select
              className="adm-select adm-sort"
              aria-label="Sort candidates"
              value={sortBy}
              onChange={(e) => setSortBy(e.target.value as typeof sortBy)}
            >
              <option value="volume">Sort: 24h volume</option>
              <option value="mcap">Sort: Market cap</option>
              <option value="holders">Sort: Holders</option>
              <option value="newest">Sort: Newest</option>
            </select>
          </div>

          {/* Desktop table */}
          <div className="adm-table-wrap">
            {visibleCandidates.length === 0 ? (
              <div className="adm-empty">
                {!contractsDeployed
                  ? "No live launches yet. Once PPPFactory is deployed, launched coins will appear here automatically."
                  : coinsQuery.isLoading
                    ? "Loading launched coins from Robinhood Chain…"
                    : "No launched coins match this filter."}
              </div>
            ) : (
              <table className="adm-table">
                <thead>
                  <tr>
                    <th>Coin</th>
                    <th className="num">Market cap</th>
                    <th className="num">24h volume</th>
                    <th className="num">Holders</th>
                    <th className="num">Fee</th>
                    <th className="num">Pick</th>
                  </tr>
                </thead>
                <tbody>
                  {visibleCandidates.map((c) => {
                    const selected = trimmedWinner.toLowerCase() === c.address.toLowerCase();
                    return (
                      <tr key={c.address} className={selected ? "selected" : undefined}>
                        <td>
                          <div className="adm-coin-cell">
                            <CoinAvatar symbol={c.symbol} uri={c.metadataURI} />
                            <div className="adm-coin-title">
                              <strong>
                                {c.name} <span style={{ color: "#68706a", fontWeight: 500 }}>${c.symbol}</span>
                              </strong>
                              <small>
                                {shortAddr(c.address)}
                                {!mockActive && (
                                  <a
                                    href={explorerAddress(c.address)}
                                    target="_blank"
                                    rel="noreferrer"
                                    aria-label={`View ${c.symbol} on Blockscout`}
                                  >
                                    <ArrowUpRight size={11} />
                                  </a>
                                )}
                              </small>
                            </div>
                          </div>
                        </td>
                        <td className="num">{shortUsd(c.mcapUsd)}</td>
                        <td className="num">{shortUsd(c.vol24hUsd)}</td>
                        <td className="num">{c.holders !== null ? c.holders.toLocaleString("en-US") : "—"}</td>
                        <td className="num">{taxSummary(c.creatorTaxBps, c.taxMode)}</td>
                        <td className="num">
                          <button
                            type="button"
                            className={selected ? "adm-btn adm-btn-sm adm-btn-primary" : "adm-btn adm-btn-sm"}
                            onClick={() => setWinnerInput(c.address)}
                          >
                            {selected ? "Selected" : "Select"}
                          </button>
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            )}
          </div>

          {/* Mobile cards */}
          <div className="adm-mobile-cards">
            {visibleCandidates.length === 0 ? (
              <div className="adm-table-wrap">
                <div className="adm-empty">
                  {!contractsDeployed
                    ? "No live launches yet. Once deployed, coins will show up here."
                    : "No coins match this filter."}
                </div>
              </div>
            ) : (
              visibleCandidates.map((c) => {
                const selected = trimmedWinner.toLowerCase() === c.address.toLowerCase();
                return (
                  <div key={c.address} className={selected ? "adm-mobile-coin selected" : "adm-mobile-coin"}>
                    <div className="adm-mobile-coin-top">
                      <div className="adm-coin-cell">
                        <CoinAvatar symbol={c.symbol} uri={c.metadataURI} />
                        <div className="adm-coin-title">
                          <strong>{c.name}</strong>
                          <small>
                            ${c.symbol} · {shortAddr(c.address)}
                          </small>
                        </div>
                      </div>
                      <button
                        type="button"
                        className={selected ? "adm-btn adm-btn-sm adm-btn-primary" : "adm-btn adm-btn-sm"}
                        onClick={() => setWinnerInput(c.address)}
                      >
                        {selected ? "Selected" : "Select"}
                      </button>
                    </div>
                    <div className="adm-mobile-coin-metrics">
                      <div>
                        <span>Mcap</span>
                        <b>{shortUsd(c.mcapUsd)}</b>
                      </div>
                      <div>
                        <span>24h vol</span>
                        <b>{shortUsd(c.vol24hUsd)}</b>
                      </div>
                      <div>
                        <span>Holders</span>
                        <b>{c.holders !== null ? c.holders.toLocaleString("en-US") : "—"}</b>
                      </div>
                    </div>
                  </div>
                );
              })
            )}
          </div>

          <hr className="adm-divider" />

          <div className="adm-form-grid">
            <div className="adm-field">
              <label className="adm-label-row" htmlFor="adm-winner-addr">
                <span>Winning token address</span>
                {selectedCandidate && <span>${selectedCandidate.symbol}</span>}
              </label>
              <input
                id="adm-winner-addr"
                className="adm-input adm-input-mono"
                placeholder="0x… (must be launched via PPPFactory)"
                value={winnerInput}
                onChange={(e) => setWinnerInput(e.target.value)}
                spellCheck={false}
              />
              {trimmedWinner && !validWinnerAddr && (
                <p className="adm-hint adm-hint-err">Enter a valid non-zero Ethereum address.</p>
              )}
              {winnerIsLaunched === false && (
                <p className="adm-hint adm-hint-err">
                  Not recognized by PPPFactory.isLaunchedToken().
                </p>
              )}
              {winnerIsLaunched === true && (
                <p className="adm-hint" style={{ color: "#2b4a07" }}>
                  Verified PPPFactory token.
                </p>
              )}
            </div>

            <div className="adm-field">
              <div className="adm-label-row">
                <span>Slippage tolerance</span>
                <span>{(pumpSlippageBps / 100).toFixed(2)}%</span>
              </div>
              <div className="adm-slippage-row">
                {SLIPPAGE_PRESETS.map((p) => (
                  <button
                    key={p.bps}
                    type="button"
                    className={pumpSlippageBps === p.bps ? "adm-pill active" : "adm-pill"}
                    onClick={() => setPumpSlippageInput(String(p.bps / 100))}
                  >
                    {p.label}
                  </button>
                ))}
                <input
                  className="adm-input"
                  style={{ width: 82, height: 32 }}
                  inputMode="decimal"
                  aria-label="Custom daily pump slippage percent"
                  value={pumpSlippageInput}
                  onChange={(e) => setPumpSlippageInput(e.target.value)}
                  placeholder="2"
                />
              </div>
            </div>
          </div>

          <div className="adm-quote-box">
            <div className="adm-quote-line">
              <span>Pot spent</span>
              <b>{vault ? `${fmtEth(vault.dailyPumpPot, 6)} ETH` : "—"}</b>
            </div>
            <div className="adm-quote-line">
              <span>Uniswap v4 quote ({shortAddr(QUOTER)})</span>
              <b>
                {pumpQuote.loading
                  ? "Quoting…"
                  : pumpQuote.amountOut !== undefined
                    ? `${fmtTok(pumpQuote.amountOut, 2)} tokens`
                    : "Not quoted yet"}
              </b>
            </div>
            <div className="adm-quote-line">
              <span>minTokensOut (with slippage)</span>
              <b>{computedPumpMinOut !== undefined ? `${fmtTok(computedPumpMinOut, 2)} tokens` : "—"}</b>
            </div>
            {pumpQuote.error && <p className="adm-hint adm-hint-err">{pumpQuote.error}</p>}
          </div>

          <div className="adm-form-grid">
            <div className="adm-field">
              <label className="adm-label-row" htmlFor="adm-pump-min">
                <span>Override minTokensOut (optional)</span>
                <span>18 decimals</span>
              </label>
              <input
                id="adm-pump-min"
                className="adm-input adm-input-mono"
                inputMode="decimal"
                placeholder={
                  pumpQuote.amountOut !== undefined
                    ? formatUnits(applySlippage(pumpQuote.amountOut, pumpSlippageBps), 18)
                    : "Leave blank to use quote minus slippage"
                }
                value={pumpMinOverride}
                onChange={(e) => setPumpMinOverride(e.target.value)}
              />
            </div>

            <div className="adm-field" style={{ justifyContent: "flex-end" }}>
              <div style={{ display: "flex", gap: 8, flexWrap: "wrap" }}>
                <button
                  type="button"
                  className="adm-btn"
                  onClick={() => void runPumpQuote()}
                  disabled={pumpQuote.loading || !validWinnerAddr}
                >
                  {pumpQuote.loading ? "Quoting…" : "Get quote"}
                </button>
                <button
                  type="button"
                  className="adm-btn adm-btn-primary"
                  style={{ flex: "1 1 180px" }}
                  disabled={Boolean(pumpDisabledReason) || pumpTx.state === "pending"}
                  onClick={() => {
                    if (computedPumpMinOut === undefined) return;
                    void submitVaultTx(
                      setPumpTx,
                      "executeDailyPump",
                      [trimmedWinner as Address, computedPumpMinOut],
                      "Submitting executeDailyPump…",
                      "Daily pump executed. Bought tokens were burned to 0x…dEaD and the timer reset +24h.",
                    );
                  }}
                >
                  Execute daily pump
                </button>
              </div>
            </div>
          </div>

          {pumpDisabledReason && <p className="adm-hint">{pumpDisabledReason}</p>}
          <TxNotice tx={pumpTx} />
        </section>

        {/* 4 & 5. CLAIM TREASURY + BUY & BURN */}
        <div className="adm-two-col">
          {/* 4. CLAIM TREASURY FEES */}
          <section className="adm-card" aria-label="Claim treasury fees">
            <div className="adm-card-head">
              <div>
                <h2>Claim treasury fees</h2>
                <p>Withdraw only the 50% protocol treasury share. Creator, Buy &amp; Burn, and Pump pots stay locked.</p>
              </div>
            </div>

            <div className="adm-quote-box">
              <div className="adm-quote-line">
                <span>Available treasuryBalance</span>
                <b>{vault ? `${fmtEth(vault.treasuryBalance, 6)} ETH` : "—"}</b>
              </div>
              <div className="adm-quote-line">
                <span>Estimated USD</span>
                <b>{vault ? ethUsdText(vault.treasuryBalance, ethUsd) : "—"}</b>
              </div>
              <div className="adm-quote-line">
                <span>Treasury recipient</span>
                <b>{onchainTreasury ? shortAddr(onchainTreasury) : "—"}</b>
              </div>
            </div>

            <button
              type="button"
              className="adm-btn adm-btn-primary"
              disabled={!canWrite || !vault || vault.treasuryBalance <= 0n || withdrawAllTx.state === "pending"}
              onClick={() =>
                void submitVaultTx(
                  setWithdrawAllTx,
                  "withdrawTreasuryFees",
                  [],
                  "Withdrawing full treasury balance…",
                  "Treasury fees withdrawn to the treasury wallet.",
                )
              }
            >
              Withdraw all (withdrawTreasuryFees)
            </button>
            <TxNotice tx={withdrawAllTx} />

            <hr className="adm-divider" />

            <div className="adm-field">
              <label className="adm-label-row" htmlFor="adm-wd-to">
                <span>Custom recipient</span>
                <span>withdrawTreasury(to, amount)</span>
              </label>
              <input
                id="adm-wd-to"
                className="adm-input adm-input-mono"
                placeholder="0x…"
                value={withdrawTo}
                onChange={(e) => setWithdrawTo(e.target.value)}
                spellCheck={false}
              />
            </div>

            <div className="adm-field">
              <label className="adm-label-row" htmlFor="adm-wd-amt">
                <span>Amount (ETH)</span>
                <button
                  type="button"
                  className="adm-btn adm-btn-sm adm-btn-ghost"
                  style={{ height: 22, padding: "0 6px" }}
                  disabled={!vault || vault.treasuryBalance <= 0n}
                  onClick={() => vault && setWithdrawAmount(formatEther(vault.treasuryBalance))}
                >
                  Max
                </button>
              </label>
              <input
                id="adm-wd-amt"
                className="adm-input adm-input-mono"
                inputMode="decimal"
                placeholder="0.5"
                value={withdrawAmount}
                onChange={(e) => setWithdrawAmount(e.target.value)}
              />
            </div>

            <button
              type="button"
              className="adm-btn"
              disabled={!canWrite || !customToValid || !customAmountValid || withdrawCustomTx.state === "pending"}
              onClick={() => {
                if (!customAmountWei) return;
                void submitVaultTx(
                  setWithdrawCustomTx,
                  "withdrawTreasury",
                  [customToTrimmed as Address, customAmountWei],
                  "Submitting withdrawTreasury…",
                  "Custom treasury withdrawal confirmed.",
                );
              }}
            >
              Withdraw custom amount
            </button>
            <TxNotice tx={withdrawCustomTx} />
          </section>

          {/* 5. BUY & BURN PPP */}
          <section className="adm-card" aria-label="Buy and burn PPP">
            <div className="adm-card-head">
              <div>
                <h2>Buy &amp; Burn $PPP</h2>
                <p>Spends the locked 30% bucket on Uniswap v4 and burns bought $PPP to 0x…dEaD.</p>
              </div>
              <span className="adm-badge">
                <Flame size={12} />
                {vault ? `${fmtEth(vault.pppBuyBurnPot, 4)} ETH` : "—"}
              </span>
            </div>

            {!pppTokenSet && contractsDeployed ? (
              <div className="adm-explainer">
                <strong>Flagship $PPP token is not set yet.</strong> Call{" "}
                <code>setPppToken(token)</code> once with a coin launched via PPPFactory. This is
                permanent and cannot be changed later.
              </div>
            ) : null}

            {!pppTokenSet ? (
              <div className="adm-field">
                <label className="adm-label-row" htmlFor="adm-ppp-addr">
                  <span>Flagship $PPP token address</span>
                  <span>One-time</span>
                </label>
                <div style={{ display: "flex", gap: 8, flexWrap: "wrap" }}>
                  <input
                    id="adm-ppp-addr"
                    className="adm-input adm-input-mono"
                    style={{ flex: "1 1 200px" }}
                    placeholder="0x…"
                    value={pppInput}
                    onChange={(e) => setPppInput(e.target.value)}
                    spellCheck={false}
                  />
                  <button
                    type="button"
                    className="adm-btn adm-btn-primary"
                    disabled={
                      !canWrite ||
                      !isAddress(pppInput.trim()) ||
                      pppInput.trim().toLowerCase() === ZERO_ADDRESS.toLowerCase() ||
                      setPppTx.state === "pending"
                    }
                    onClick={() =>
                      void submitVaultTx(
                        setSetPppTx,
                        "setPppToken",
                        [pppInput.trim() as Address],
                        "Setting flagship $PPP token…",
                        "Flagship $PPP token locked in PPPFeeVault.",
                      )
                    }
                  >
                    Set $PPP token
                  </button>
                </div>
                <TxNotice tx={setPppTx} />
              </div>
            ) : (
              <div className="adm-quote-box">
                <div className="adm-quote-line">
                  <span>Flagship $PPP</span>
                  <a
                    className="adm-link"
                    href={explorerAddress(vault!.pppToken)}
                    target="_blank"
                    rel="noreferrer"
                    style={{ display: "inline-flex", alignItems: "center", gap: 3 }}
                  >
                    {shortAddr(vault!.pppToken)} <ArrowUpRight size={11} />
                  </a>
                </div>
                <div className="adm-quote-line">
                  <span>Bucket available</span>
                  <b>{fmtEth(vault!.pppBuyBurnPot, 6)} ETH</b>
                </div>
                <div className="adm-quote-line">
                  <span>Lifetime burned</span>
                  <b>
                    {fmtTok(vault!.totalPppTokensBurned, 2)} ({fmtEth(vault!.totalPppEthBurned, 4)} ETH)
                  </b>
                </div>
              </div>
            )}

            <div className="adm-field">
              <div className="adm-label-row">
                <span>Slippage tolerance</span>
                <span>{(burnSlippageBps / 100).toFixed(2)}%</span>
              </div>
              <div className="adm-slippage-row">
                {SLIPPAGE_PRESETS.map((p) => (
                  <button
                    key={p.bps}
                    type="button"
                    className={burnSlippageBps === p.bps ? "adm-pill active" : "adm-pill"}
                    onClick={() => setBurnSlippageInput(String(p.bps / 100))}
                  >
                    {p.label}
                  </button>
                ))}
                <input
                  className="adm-input"
                  style={{ width: 82, height: 32 }}
                  inputMode="decimal"
                  aria-label="Custom buy and burn slippage percent"
                  value={burnSlippageInput}
                  onChange={(e) => setBurnSlippageInput(e.target.value)}
                  placeholder="2"
                />
              </div>
            </div>

            <div className="adm-quote-box">
              <div className="adm-quote-line">
                <span>Uniswap v4 quote ({shortAddr(QUOTER)})</span>
                <b>
                  {burnQuote.loading
                    ? "Quoting…"
                    : burnQuote.amountOut !== undefined
                      ? `${fmtTok(burnQuote.amountOut, 2)} $PPP`
                      : "Not quoted yet"}
                </b>
              </div>
              <div className="adm-quote-line">
                <span>minTokensOut</span>
                <b>{computedBurnMinOut !== undefined ? `${fmtTok(computedBurnMinOut, 2)} $PPP` : "—"}</b>
              </div>
              {burnQuote.error && <p className="adm-hint adm-hint-err">{burnQuote.error}</p>}
            </div>

            <div className="adm-field">
              <label className="adm-label-row" htmlFor="adm-burn-min">
                <span>Override minTokensOut (optional)</span>
                <span>18 decimals</span>
              </label>
              <input
                id="adm-burn-min"
                className="adm-input adm-input-mono"
                inputMode="decimal"
                placeholder={
                  burnQuote.amountOut !== undefined
                    ? formatUnits(applySlippage(burnQuote.amountOut, burnSlippageBps), 18)
                    : "Leave blank to use quote minus slippage"
                }
                value={burnMinOverride}
                onChange={(e) => setBurnMinOverride(e.target.value)}
              />
            </div>

            <div style={{ display: "flex", gap: 8, flexWrap: "wrap" }}>
              <button
                type="button"
                className="adm-btn"
                onClick={() => void runBurnQuote()}
                disabled={burnQuote.loading || !pppTokenSet}
              >
                {burnQuote.loading ? "Quoting…" : "Get quote"}
              </button>
              <button
                type="button"
                className="adm-btn adm-btn-primary"
                style={{ flex: "1 1 180px" }}
                disabled={Boolean(burnDisabledReason) || burnTx.state === "pending"}
                onClick={() => {
                  if (computedBurnMinOut === undefined) return;
                  void submitVaultTx(
                    setBurnTx,
                    "executePppBuyAndBurn",
                    [computedBurnMinOut],
                    "Submitting executePppBuyAndBurn…",
                    "Buy & Burn confirmed. Bought $PPP was sent directly to 0x…dEaD.",
                  );
                }}
              >
                Buy &amp; Burn PPP
              </button>
            </div>
            {burnDisabledReason && <p className="adm-hint">{burnDisabledReason}</p>}
            <TxNotice tx={burnTx} />
          </section>
        </div>

        <footer style={{ paddingTop: 8, fontSize: 12.5, color: "#68706a", display: "flex", justifyContent: "space-between", flexWrap: "wrap", gap: 8 }}>
          <span style={{ display: "inline-flex", alignItems: "center", gap: 5 }}>
            <CheckCircle2 size={13} />
            Robinhood Chain Mainnet (4663) · UI gate is cosmetic; all writes require treasury onchain.
          </span>
          <span>Unlisted route · noindex</span>
        </footer>
      </main>
    </div>
  );
}
