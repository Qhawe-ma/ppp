import { useMemo, type ReactNode } from "react";
import { useDisconnect } from "wagmi";
import { WalletAuthContext, type WalletAuthValue } from "./walletContext";

export { useWalletAuth } from "./walletContext";

export function FallbackWalletBridge({ children }: { children: ReactNode }) {
  const { disconnectAsync, isPending } = useDisconnect();
  const value = useMemo<WalletAuthValue>(
    () => ({
      privyEnabled: false,
      ready: true,
      connecting: isPending,
      login: () => undefined,
      connectWallet: () => undefined,
      logout: async () => {
        await disconnectAsync();
      },
    }),
    [disconnectAsync, isPending],
  );
  return <WalletAuthContext.Provider value={value}>{children}</WalletAuthContext.Provider>;
}
