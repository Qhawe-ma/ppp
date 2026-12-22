import { useMemo, type ReactNode } from "react";
import { useConnectWallet, useLogin, usePrivy } from "@privy-io/react-auth";
import { useDisconnect } from "wagmi";
import { WalletAuthContext, type WalletAuthValue } from "./walletContext";

export function PrivyWalletBridge({ children }: { children: ReactNode }) {
  const { ready, authenticated, logout } = usePrivy();
  const { login } = useLogin();
  const { connectWallet } = useConnectWallet();
  const { disconnectAsync } = useDisconnect();

  const value = useMemo<WalletAuthValue>(
    () => ({
      privyEnabled: true,
      ready,
      connecting: !ready,
      login: () => {
        if (!ready) return;
        if (authenticated) {
          connectWallet({ walletChainType: "ethereum-only" });
          return;
        }
        login({ loginMethods: ["wallet", "email", "passkey"], walletChainType: "ethereum-only" });
      },
      connectWallet: () => {
        if (!ready) return;
        connectWallet({ walletChainType: "ethereum-only" });
      },
      logout: async () => {
        await logout();
        try {
          await disconnectAsync();
        } catch {
          // Privy already cleared the session; injected wallets may refuse a programmatic disconnect.
        }
      },
    }),
    [authenticated, connectWallet, disconnectAsync, login, logout, ready],
  );

  return <WalletAuthContext.Provider value={value}>{children}</WalletAuthContext.Provider>;
}
