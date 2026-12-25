import { useEffect, useRef, useState, type CSSProperties } from "react";

const DAYS = 30;

/** Looping 0..1 progress driven by requestAnimationFrame. Holds at the end before restarting. */
function useLoop(durationMs: number, holdMs = 1800, still = 0.5) {
  const [p, setP] = useState(0);
  const [reduced, setReduced] = useState(false);
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const mq = window.matchMedia("(prefers-reduced-motion: reduce)");
    const apply = () => setReduced(mq.matches);
    apply();
    mq.addEventListener?.("change", apply);
    return () => mq.removeEventListener?.("change", apply);
  }, []);
  useEffect(() => {
    if (reduced) {
      setP(still);
      return;
    }
    let raf = 0;
    let start = performance.now();
    let visible = true;
    let pausedAt = 0;
    const el = ref.current;
    const io =
      el && "IntersectionObserver" in window
        ? new IntersectionObserver(([e]) => {
            if (e.isIntersecting && !visible) start += performance.now() - pausedAt;
            if (!e.isIntersecting && visible) pausedAt = performance.now();
            visible = e.isIntersecting;
          })
        : null;
    if (io && el) io.observe(el);
    const tick = (now: number) => {
      if (visible) {
        const t = (now - start) % (durationMs + holdMs);
        setP(Math.min(1, t / durationMs));
      }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => {
      cancelAnimationFrame(raf);
      io?.disconnect();
    };
  }, [durationMs, holdMs, reduced, still]);
  return { p, ref, reduced };
}

function fmt(n: number): string {
  if (n >= 1_000_000) return (n / 1_000_000).toLocaleString("en-US", { maximumFractionDigits: 2 }) + "M";
  return Math.round(n).toLocaleString("en-US");
}

const PRESETS: { label: string; bag: number; perDay: string }[] = [
  { label: "100K", bag: 100_000, perDay: "3,333" },
  { label: "1M", bag: 1_000_000, perDay: "33,333" },
  { label: "10M", bag: 10_000_000, perDay: "333,333" },
  { label: "40M", bag: 40_000_000, perDay: "1.33M" },
];

function perDayLabel(bag: number): string {
  const hit = PRESETS.find((x) => x.bag === bag);
  return hit ? hit.perDay : fmt(bag / DAYS);
}

function BagDrain() {
  const [bag, setBag] = useState(1_000_000);
  const { p, ref } = useLoop(9000, 2000, 0.5);
  const day = Math.min(DAYS, Math.floor(p * DAYS + 1e-6));
  const left = bag * (1 - day / DAYS);
  const sold = bag - left;
  // slider position on a log scale from 10K to 100M
  const sliderPos = Math.round((Math.log10(bag) - 4) * 25);
  return (
    <div className="ppBlock" ref={ref}>
      <h3>Watch a bag drain</h3>
      <p className="ppSub">
        A {fmt(bag)} bag sells {perDayLabel(bag)} a day. Pick a size. Every one is out on Day 30.
      </p>
      <div className="ppChips" role="group" aria-label="Bag size">
        {PRESETS.map((x) => (
          <button
            key={x.label}
            type="button"
            className={"ppChip" + (bag === x.bag ? " on" : "")}
            aria-pressed={bag === x.bag}
            onClick={() => setBag(x.bag)}
          >
            {x.label}
            <small>{x.perDay}/day</small>
          </button>
        ))}
      </div>
      <label className="ppSlider">
        <span>Custom bag: {fmt(bag)}</span>
        <input
          type="range"
          min={0}
          max={100}
          value={sliderPos}
          aria-label="Custom bag size"
          onChange={(e) => {
            const v = Math.pow(10, 4 + Number(e.target.value) / 25);
            const mag = Math.pow(10, Math.floor(Math.log10(v)) - 1);
            setBag(Math.round(v / mag) * mag);
          }}
        />
      </label>
      <div className="ppReadout">
        <b className="ppDay">Day {day}</b>
        <span>
          Sold so far <b>{fmt(sold)}</b>
        </span>
        <span>
          Left <b>{fmt(left)}</b>
        </span>
      </div>
      <div className="ppBar" aria-hidden="true">
        <div className="ppFill" style={{ width: (100 * (1 - day / DAYS)).toFixed(2) + "%" }} />
      </div>
      <div className="ppTicks" aria-hidden="true">
        <span>Day 0</span>
        <span>Day 15</span>
        <span>Day 30</span>
      </div>
      {day === DAYS && <p className="ppDone">Out on Day 30.</p>}
    </div>
  );
}

function SplitCompare() {
  const { p, ref } = useLoop(9000, 2000, 0.5);
  const day = Math.min(DAYS, Math.floor(p * DAYS + 1e-6));
  const frac = 1 - day / DAYS;
  const w = (frac * 100).toFixed(2) + "%";
  return (
    <div className="ppBlock" ref={ref}>
      <h3>Splitting doesn't help</h3>
      <p className="ppSub">
        One wallet with 40M, or 20 wallets with 2M each. Both sell 1.33M a day combined, and both are out on Day 30.
      </p>
      <div className="ppSplit">
        <div className="ppSplitCol">
          <div className="ppSplitHead">
            <b>1 wallet with 40M</b>
          </div>
          <div className="ppBar ppBarTall" aria-hidden="true">
            <div className="ppFill" style={{ width: w }} />
          </div>
          <small>{fmt(40_000_000 * frac)} left</small>
        </div>
        <div className="ppSplitCol">
          <div className="ppSplitHead">
            <b>20 wallets with 2M each</b>
          </div>
          <div className="ppGrid" aria-hidden="true">
            {Array.from({ length: 20 }, (_, i) => (
              <div className="ppMini" key={i}>
                <div className="ppFill" style={{ width: w }} />
              </div>
            ))}
          </div>
          <small>{fmt(40_000_000 * frac)} left in total</small>
        </div>
      </div>
      <div className="ppReadout">
        <b className="ppDay">Day {day}</b>
        <span>Both sold {fmt(40_000_000 * (day / DAYS))} so far</span>
      </div>
    </div>
  );
}

function SpeedTravels() {
  // phases: 0-0.25 before, 0.25-0.6 moving, 0.6-1 after
  const { p, ref, reduced } = useLoop(7000, 2200, 1);
  const moving = p >= 0.25 && p < 0.6;
  const after = p >= 0.6;
  const t = moving ? (p - 0.25) / 0.35 : after ? 1 : 0;
  const ease = t * t * (3 - 2 * t);
  return (
    <div className="ppBlock" ref={ref}>
      <h3>Sell speed moves with the coins</h3>
      <p className="ppSub">
        Send 100K from a 1M wallet to a new wallet. 3,333 a day goes with it, and 30,000 a day stays behind.
      </p>
      <div className={"ppTransfer" + (reduced ? " still" : "")}>
        <div className="ppWallet">
          <small>Wallet A</small>
          <b>{after ? "900K" : "1M"}</b>
          <div className="ppBar ppBarSmall" aria-hidden="true">
            <div className="ppFill" style={{ width: after ? "90%" : "100%" }} />
          </div>
          <span className="ppBadge">{after ? "30,000" : "33,333"} a day</span>
        </div>
        <div className="ppLane" aria-hidden="true">
          <div className="ppPacket" style={{ "--t": ease.toFixed(3), opacity: moving ? 1 : 0 } as CSSProperties}>
            <b>100K</b>
            <span>3,333 a day</span>
          </div>
        </div>
        <div className={"ppWallet" + (after ? "" : " empty")}>
          <small>New wallet</small>
          <b>{after ? "100K" : "0"}</b>
          <div className="ppBar ppBarSmall" aria-hidden="true">
            <div className="ppFill" style={{ width: after ? "10%" : "0%" }} />
          </div>
          <span className={"ppBadge" + (after ? "" : " off")}>{after ? "3,333 a day" : "no coins yet"}</span>
        </div>
      </div>
      <p className="ppNote">
        {after
          ? "30,000 + 3,333 = 33,333 a day. Same speed as before, so nothing got faster."
          : "Before: 1M in Wallet A sells 33,333 a day."}
      </p>
    </div>
  );
}

function DailyWindow() {
  const { p, ref } = useLoop(8000, 1200, 0.6);
  const hours = p * 24;
  const R = 34;
  const C = 2 * Math.PI * R;
  return (
    <div className="ppBlock" ref={ref}>
      <h3>Your 24 hour window</h3>
      <div className="ppWindow">
        <svg className="ppRing" viewBox="0 0 80 80" aria-hidden="true">
          <circle cx="40" cy="40" r={R} className="ppRingTrack" />
          <circle
            cx="40"
            cy="40"
            r={R}
            className="ppRingFill"
            strokeDasharray={C}
            strokeDashoffset={C * (1 - p)}
            transform="rotate(-90 40 40)"
          />
          <text x="40" y="38" textAnchor="middle" className="ppRingText">
            {Math.floor(hours)}h
          </text>
          <text x="40" y="51" textAnchor="middle" className="ppRingSub">
            of 24h
          </text>
        </svg>
        <div>
          <p className="ppSub">
            Your first sell starts a 24 hour window. When it fills up, your daily amount resets and you can sell your 1/30 again.
          </p>
          <p className="ppSub">Bags of 100 tokens or less can always sell everything.</p>
        </div>
      </div>
    </div>
  );
}

export function PumpPaceExplainer() {
  return (
    <div className="ppExplainer">
      <BagDrain />
      <SplitCompare />
      <SpeedTravels />
      <DailyWindow />
    </div>
  );
}
