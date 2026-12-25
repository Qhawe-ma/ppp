/// <reference types="vite/client" />

interface ImportMetaEnv {
  readonly VITE_PRIVY_APP_ID?: string;
  readonly VITE_PPP_FACTORY_ADDRESS?: string;
  readonly VITE_PPP_HOOK_ADDRESS?: string;
  readonly VITE_PPP_FEE_VAULT_ADDRESS?: string;
  readonly VITE_PPP_TOKEN_ADDRESS?: string;
  readonly VITE_ROBINHOOD_RPC_URL?: string;
  readonly VITE_UNIVERSAL_ROUTER_ADDRESS?: string;
  readonly VITE_ADMIN_ADDRESS?: string;
}

interface ImportMeta {
  readonly env: ImportMetaEnv;
}
