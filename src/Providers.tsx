import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { Component, lazy, Suspense, useState, type ErrorInfo, type ReactNode } from "react";
import { WagmiProvider, createConfig, http } from "wagmi";
import { injected } from "wagmi/connectors";
import { robinhoodChain } from "./lib/chain";
import { RPC_URL } from "./lib/contracts";
import { PRIVY_ENABLED } from "./lib/privy";
import { FallbackWalletBridge } from "./lib/wallet";

const fallbackConfig = createConfig({
  chains: [robinhoodChain],
  connectors: [injected()],
  transports: { [robinhoodChain.id]: http(RPC_URL) },
});

const PrivyProviders = lazy(() =>
  import("./PrivyProviders").then((mod) => ({ default: mod.PrivyProviders })),
);

function FallbackTree({ children }: { children: ReactNode }) {
  const [qc] = useState(() => new QueryClient());
  return (
    <WagmiProvider config={fallbackConfig}>
      <QueryClientProvider client={qc}>
        <FallbackWalletBridge>{children}</FallbackWalletBridge>
      </QueryClientProvider>
    </WagmiProvider>
  );
}

class PrivyErrorBoundary extends Component<
  { children: ReactNode; fallback: ReactNode },
  { failed: boolean }
> {
  state = { failed: false };

  static getDerivedStateFromError() {
    return { failed: true };
  }

  componentDidCatch(error: Error, info: ErrorInfo) {
    console.warn("Privy failed to initialize; using the injected-wallet fallback.", error, info.componentStack);
  }

  render() {
    return this.state.failed ? this.props.fallback : this.props.children;
  }
}

export function Providers({ children }: { children: ReactNode }) {
  if (!PRIVY_ENABLED) return <FallbackTree>{children}</FallbackTree>;

  return (
    <PrivyErrorBoundary fallback={<FallbackTree>{children}</FallbackTree>}>
      <Suspense fallback={<FallbackTree>{children}</FallbackTree>}>
        <PrivyProviders>{children}</PrivyProviders>
      </Suspense>
    </PrivyErrorBoundary>
  );
}
