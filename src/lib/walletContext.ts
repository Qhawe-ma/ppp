import { createContext, useContext } from "react";

export type WalletAuthValue = {
  privyEnabled: boolean;
  ready: boolean;
  connecting: boolean;
  login: () => void;
  connectWallet: () => void;
  logout: () => Promise<void>;
};

export const WalletAuthContext = createContext<WalletAuthValue | null>(null);

export function useWalletAuth() {
  const value = useContext(WalletAuthContext);
  if (!value) throw new Error("useWalletAuth must be used within Providers");
  return value;
}
