import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useState, type ReactNode } from "react";
import { WagmiProvider, createConfig, http } from "wagmi";
import { injected } from "wagmi/connectors";
import { robinhoodMainnet } from "./lib/chain";
import { RPC_URL } from "./lib/contracts";

const config = createConfig({
  chains: [robinhoodMainnet],
  connectors: [injected()],
  transports: { [robinhoodMainnet.id]: http(RPC_URL) },
});

export function Providers({ children }: { children: ReactNode }) {
  const [qc] = useState(() => new QueryClient());
  return (
    <WagmiProvider config={config}>
      <QueryClientProvider client={qc}>{children}</QueryClientProvider>
    </WagmiProvider>
  );
}
