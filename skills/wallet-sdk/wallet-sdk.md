# Aztec Wallet SDK - Integration Skill

## Contents

`SKILL.md` names the sections to read for each kind of question.

- [Overview](#overview)
- [Architecture at a Glance](#architecture-at-a-glance)
- [Package Exports](#package-exports)
- [PART 1: dApp Integration (Frontend)](#part-1-dapp-integration-frontend)
  - [Step 1: Configure WalletManager and Discover Wallets](#step-1-configure-walletmanager-and-discover-wallets)
  - [Step 2: Establish Secure Channel (Emoji Verification)](#step-2-establish-secure-channel-emoji-verification)
  - [Step 3: Request Capabilities (Account Selection)](#step-3-request-capabilities-account-selection)
  - [Step 4: Register Contracts](#step-4-register-contracts)
  - [Step 5: Send Transactions](#step-5-send-transactions)
  - [Step 6: Simulate (View) Calls](#step-6-simulate-view-calls)
  - [Step 7: Handle Disconnection](#step-7-handle-disconnection)
- [Complete React Integration Example](#complete-react-integration-example)
  - [Wallet Service (Pure Functions)](#wallet-service-pure-functions)
  - [Wallet Context (State Management)](#wallet-context-state-management)
  - [Onboarding Modal UI (Discovery + Verification + Account Selection)](#onboarding-modal-ui-discovery--verification--account-selection)
- [Capability Manifest Reference](#capability-manifest-reference)
  - [Capability Types](#capability-types)
  - [Scoping with ContractFunctionPattern](#scoping-with-contractfunctionpattern)
  - [Full Manifest Example (DEX App)](#full-manifest-example-dex-app)
  - [Capability Manifest Design Guide](#capability-manifest-design-guide)
- [Wallet Interface Methods (Complete Reference)](#wallet-interface-methods-complete-reference)
  - [Account & Authorization](#account--authorization)
  - [Transaction Execution](#transaction-execution)
  - [Contract Management](#contract-management)
  - [Events](#events)
- [PART 2: Wallet Extension Development](#part-2-wallet-extension-development)
  - [Content Script (Pure Relay)](#content-script-pure-relay)
  - [Background Script (Connection Handler)](#background-script-connection-handler)
  - [Implementing BaseWallet (Wallet Logic)](#implementing-basewallet-wallet-logic)
- [Emoji Verification System](#emoji-verification-system)
- [Error Handling Best Practices](#error-handling-best-practices)
- [Key Patterns from Reference Implementation](#key-patterns-from-reference-implementation)
  - [1. Context Layering (Recommended)](#1-context-layering-recommended)
  - [2. Refs for Provider Cleanup](#2-refs-for-provider-cleanup)
  - [3. Discovery as Streaming](#3-discovery-as-streaming)
  - [4. Always Offer Embedded Wallet Fallback](#4-always-offer-embedded-wallet-fallback)
- [Architecture & UX Patterns (from production dApps)](#architecture--ux-patterns-from-production-dapps)
  - [1. The Connection Lifecycle is Six Distinct Phases](#1-the-connection-lifecycle-is-six-distinct-phases)
  - [2. Separate Channel Verification from Account Selection](#2-separate-channel-verification-from-account-selection)
  - [3. Simulation Capabilities: utility vs transaction Scope](#3-simulation-capabilities-utility-vs-transaction-scope)
  - [4. Disconnect Handler Grace Period (HMR/Fast Refresh)](#4-disconnect-handler-grace-period-hmrfast-refresh)
  - [5. Wallet Adapter Cache Invalidation via Query Key](#5-wallet-adapter-cache-invalidation-via-query-key)
  - [6. Use Selected Account in Adapter, Not `getAccounts()[0]`](#6-use-selected-account-in-adapter-not-getaccounts0)
  - [7. Account Switching UX: Inline in Dropdown, Not a Modal](#7-account-switching-ux-inline-in-dropdown-not-a-modal)
  - [8. Guard Against Concurrent Flow Operations](#8-guard-against-concurrent-flow-operations)
- [Common Bridge Patterns (L1-L2)](#common-bridge-patterns-l1-l2)
  - [L1 to L2 Claim (after depositing on L1)](#l1-to-l2-claim-after-depositing-on-l1)
  - [L2 to L1 Exit (Burn + Withdraw)](#l2-to-l1-exit-burn--withdraw)
  - [Waiting for Block Sync / Proof](#waiting-for-block-sync--proof)
- [Gotchas & Lessons Learned (from real integration)](#gotchas--lessons-learned-from-real-integration)
  - [ChainInfo: correct values AND correct types](#chaininfo-correct-values-and-correct-types)
  - [Account objects are `{ alias, item }` wrappers](#account-objects-are--alias-item--wrappers)
  - [`requestCapabilities` MUST be the primary flow for external wallets](#requestcapabilities-must-be-the-primary-flow-for-external-wallets)
  - [Don't send empty `contracts` array in capabilities](#dont-send-empty-contracts-array-in-capabilities)
  - [`WalletProvider.icon` may be undefined](#walletprovidericon-may-be-undefined)
  - [Show "Connect External" button early](#show-connect-external-button-early)
  - [Understanding the two timeouts: discovery vs ECDH handshake](#understanding-the-two-timeouts-discovery-vs-ecdh-handshake)
  - [Discovery timing: use `onWalletDiscovered` with a grace-then-connect pattern](#discovery-timing-use-onwalletdiscovered-with-a-grace-then-connect-pattern)
  - [Race condition: discovery grace timer vs user interaction](#race-condition-discovery-grace-timer-vs-user-interaction)
  - [COOP/COEP headers required for `Contract.at()` and `.simulate()`](#coopcoep-headers-required-for-contractat-and-simulate)
  - [Register contracts with PXE before simulate/send](#register-contracts-with-pxe-before-simulatesend)
  - [`createAuthWit` uses `call` (not `action`), and needs `getFunctionCall()`](#createauthwit-uses-call-not-action-and-needs-getfunctioncall)
  - [`.send()` resolves to `{ receipt }` — no `.wait()`](#send-resolves-to--receipt---no-wait)
  - [Import paths: `@aztec-labs/aztec.js/contracts` (plural)](#import-paths-aztec-labsaztecjscontracts-plural)
  - [`AztecAddress.toString()` on Aliased objects returns `[object Object]`](#aztecaddresstostring-on-aliased-objects-returns-object-object)
  - [Defer wallet discovery to user action, not page load](#defer-wallet-discovery-to-user-action-not-page-load)
  - [Token contract: `balance_of_public` is in `nonDispatchPublicFunctions`](#token-contract-balance_of_public-is-in-nondispatchpublicfunctions)
- [Troubleshooting](#troubleshooting)
  - [No wallets discovered](#no-wallets-discovered)
  - ["Key exchange timeout" during connection](#key-exchange-timeout-during-connection)
  - [Emoji verification fails (emojis don't match)](#emoji-verification-fails-emojis-dont-match)
  - [Wallet disconnects unexpectedly](#wallet-disconnects-unexpectedly)
  - ["Method not authorized" errors](#method-not-authorized-errors)
  - [Transaction simulation failures / "contract is not registered" errors](#transaction-simulation-failures--contract-is-not-registered-errors)
  - [`proc_exit` / Barretenberg WASM crash in browser](#proc_exit--barretenberg-wasm-crash-in-browser)
- [Important Types Quick Reference](#important-types-quick-reference)

## Overview

The **Aztec Wallet SDK** (`@aztec-labs/wallet-sdk`) is the standard way for dApps to discover, connect to, and communicate with Aztec wallets (browser extensions or web wallets). It provides encrypted communication channels, emoji-based MITM verification, capability-based authorization, and a full `Wallet` interface for sending transactions, simulating calls, and managing contracts.

The examples target **Aztec 6.x** (checked against 6.1.0), published under `@aztec-labs/*`. 5.x and older publish under `@aztec/*`; never mix the two scopes in one app.

This skill covers **two audiences**:
1. **dApp developers** integrating a wallet connection into their frontend (most common)
2. **Wallet developers** building a wallet extension or web wallet

---

## Architecture at a Glance

```
┌─────────────────┐   window.postMessage   ┌──────────────────┐   browser.runtime   ┌────────────────────┐
│   dApp          │◄──(discovery + port)──►│  Content Script  │◄──────────────────►│  Background Script │
│   (web page)    │                        │  (message relay) │                    │  (wallet logic)    │
└─────────────────┘                        └──────────────────┘                    └────────────────────┘
       │                                            │
       │              MessagePort                   │
       └──────(ECDH key exchange + AES-GCM)─────────┘
```

**Connection Flow:**
1. **Discovery** - dApp broadcasts `aztec-wallet-discovery` via `window.postMessage`; wallet content scripts relay to background; wallet responds with `WalletInfo` + a `MessagePort`
2. **Key Exchange** - ECDH P-256 key exchange over the `MessagePort`; both sides derive AES-256-GCM encryption key + verification hash via HKDF
3. **Emoji Verification** - Verification hash converted to 3x3 emoji grid using `hashToEmoji()`; user visually confirms both sides show same emojis (anti-MITM)
4. **Encrypted Channel** - All subsequent `Wallet` interface method calls are encrypted with AES-256-GCM over the `MessagePort`

---

## Package Exports

```typescript
// dApp-side: wallet discovery & connection
import { WalletManager, type WalletProvider, type PendingConnection, type DiscoverySession } from '@aztec-labs/wallet-sdk/manager';

// Emoji verification utility
import { hashToEmoji } from '@aztec-labs/wallet-sdk/crypto';

// Wallet-side: browser extension handlers
import { BackgroundConnectionHandler, ContentScriptConnectionHandler } from '@aztec-labs/wallet-sdk/extension/handlers';

// Wallet-side: abstract base wallet class
import { BaseWallet } from '@aztec-labs/wallet-sdk/base-wallet';

// Shared message types
import { WalletMessageType } from '@aztec-labs/wallet-sdk/types';
```

---

## PART 1: dApp Integration (Frontend)

### Step 1: Configure WalletManager and Discover Wallets

```typescript
import { WalletManager, type WalletProvider, type DiscoverySession } from '@aztec-labs/wallet-sdk/manager';
import type { ChainInfo } from '@aztec-labs/aztec.js/account';
import { Fr } from '@aztec-labs/aztec.js/fields';

// Get chain info from your Aztec node (MUST await + wrap in Fr)
const [chainId, version] = await Promise.all([node.getChainId(), node.getVersion()]);
const chainInfo: ChainInfo = {
  chainId: new Fr(chainId),
  version: new Fr(version),
};

// Configure manager and start discovery
const manager = WalletManager.configure({
  extensions: { enabled: true },
  // Optional: restrict to specific extensions
  // extensions: { enabled: true, allowList: ['specific-extension-id'] },
  // Optional: web wallets
  // webWallets: { urls: ['https://wallet.example.com'] },
});

const discoveredWallets: WalletProvider[] = [];
const discovery: DiscoverySession = manager.getAvailableWallets({
  chainInfo,
  appId: 'My dApp',         // Shown by the wallet: use the manifest's metadata.name (Step 3)
  timeout: 60000,           // Discovery timeout in ms (default: 60000)
  onWalletDiscovered: (provider: WalletProvider) => {
    // Called immediately as each wallet responds to discovery:
    // show it at once so the user can pick it (Step 2) while discovery still runs
    discoveredWallets.push(provider);
    console.log(`Found wallet: ${provider.name} (${provider.id})`);
  },
});

// Alternative: stream with for-await and render each wallet inside the loop. The loop
// only ends at the timeout or on cancel(): never wait for it before connecting.
// for await (const provider of discovery.wallets) { renderWallet(provider); }

// discovery.cancel();    // Stop discovery early
// await discovery.done;  // Resolves at the timeout or on cancel()
```

### Step 2: Establish Secure Channel (Emoji Verification)

```typescript
import { hashToEmoji } from '@aztec-labs/wallet-sdk/crypto';
import type { PendingConnection } from '@aztec-labs/wallet-sdk/manager';

// The user picks from the list while discovery is still running (see "Discovery timing" in the gotchas)
const selectedProvider: WalletProvider = await pickWallet(discoveredWallets);

// Initiate key exchange
const pending: PendingConnection = await selectedProvider.establishSecureChannel('My dApp');

// Convert verification hash to emoji grid for display
const emojis = hashToEmoji(pending.verificationHash);
// Returns something like: "🔵🦋🎯🐼🌟🎲🦊🐸💎"

// Display emojis to user in a 3x3 grid:
// 🔵 🦋 🎯
// 🐼 🌟 🎲
// 🦊 🐸 💎

// User confirms emojis match what the wallet shows
const wallet = await pending.confirm();  // Returns a Wallet instance

// OR user says emojis don't match
// pending.cancel();
```

### Step 3: Request Capabilities (Account Selection)

After confirming the secure channel, request capabilities to get accounts and declare what your app needs:

```typescript
import type { Aliased, AppCapabilities } from '@aztec-labs/aztec.js/wallet';
import type { AztecAddress } from '@aztec-labs/aztec.js/addresses';
import { requestAccounts } from './services/requestAccounts';

const manifest: AppCapabilities = {
  version: '1.0',
  metadata: {
    name: 'My dApp',
    version: '1.0.0',
    description: 'Description of my application',
    url: 'https://mydapp.example.com',
  },
  capabilities: [
    // Request account access
    {
      type: 'accounts',
      canGet: true,
      // Add canCreateAuthWit: true only if your app creates auth witnesses
    },

    // Request contract registration (specify your contract addresses)
    {
      type: 'contracts',
      contracts: [myContractAddress, tokenAddress],
      canRegister: true,
      canGetMetadata: true,
    },

    // Request simulation permissions (auto-approved, no per-call popup)
    {
      type: 'simulation',
      utilities: {
        scope: [
          { contract: tokenAddress, function: 'balance_of_private' },
        ],
      },
      transactions: {
        scope: [
          { contract: tokenAddress, function: 'balance_of_public' },
        ],
      },
    },

    // Request transaction permissions (wallet shows per-tx approval)
    {
      type: 'transaction',
      scope: [
        { contract: myContractAddress, function: 'my_function' },
        { contract: tokenAddress, function: 'transfer' },  // sent in Step 5
      ],
    },
  ],
};

// requestAccounts() is defined in "Fallback: requestCapabilities() → getAccounts()". It throws when the user
// denies the request: show the error and let the user retry.
const accounts: Aliased<AztecAddress>[] = await requestAccounts(wallet, manifest);

if (accounts.length === 0) {
  // The user shared no account: say so and let them ask again. Do not call getAccounts() here.
  throw new Error('No accounts granted');
}

// Use the only account, or let the user pick one by alias
const selectedAccount = accounts.length === 1 ? accounts[0] : await pickAccount(accounts);
const address = selectedAccount.item;  // AztecAddress object
const label = selectedAccount.alias;   // Human-readable name, e.g. "Main Account"
console.log(`Using account: ${label} (${address.toString().slice(0, 14)}...)`);
```

### Step 4: Register Contracts

Before interacting with contracts, register them with the wallet:

```typescript
import { TokenContract } from '@aztec-labs/noir-contracts.js/Token';

// Register a contract instance + artifact
await wallet.registerContract(contractInstance, contractArtifact);

// Omit the artifact if its contract class is already registered.
await wallet.registerContract(contractInstance);

// Register a sender, so the wallet finds private notes and events that address sends
await wallet.registerSender(otherAddress, 'Optional Alias');
```

### Step 5: Send Transactions

```typescript
import { Contract } from '@aztec-labs/aztec.js/contracts';
import { TokenContractArtifact } from '@aztec-labs/noir-contracts.js/Token';

// Create a contract instance connected to the wallet
const token = Contract.at(tokenAddress, TokenContractArtifact, wallet);

// Send a transaction: send() resolves once it is mined
const { receipt } = await token.methods
  .transfer(recipientAddress, amount)
  .send({ from: address });
console.log(`TX mined: ${receipt.txHash}`);
```

### Step 6: Simulate (View) Calls

```typescript
// Simulate a utility function (unconstrained / view call); .simulate() runs it
// through wallet.executeUtility() and decodes the result
const { result: balance } = await token.methods.balance_of_private(address).simulate({ from: address });

// The raw call: a FunctionCall plus the accounts whose private state it may read;
// utilityResult.result holds the undecoded return fields
const utilityResult = await wallet.executeUtility(
  await token.methods.balance_of_private(address).getFunctionCall(),
  { scopes: [address] },
);

// Simulate a transaction (without sending)
const simResult = await wallet.simulateTx(executionPayload, {
  from: address,
});
```

### Step 7: Handle Disconnection

```typescript
// Register disconnect handler
const unsubscribe = selectedProvider.onDisconnect(() => {
  console.log('Wallet disconnected unexpectedly!');
  // Reset UI to disconnected state
  // Optionally restart discovery
});

// Check if still connected
if (selectedProvider.isDisconnected()) {
  console.log('Wallet is no longer connected');
}

// Explicitly disconnect
await selectedProvider.disconnect();

// Cleanup
unsubscribe();
```

---

## Complete React Integration Example

Here's a recommended React architecture based on the reference implementation (GregoSwap):

### Wallet Service (Pure Functions)

```typescript
// src/services/walletService.ts
import { WalletManager, type WalletProvider, type PendingConnection, type DiscoverySession } from '@aztec-labs/wallet-sdk/manager';
import type { ChainInfo } from '@aztec-labs/aztec.js/account';

const APP_ID = 'My dApp';  // must equal metadata.name in every manifest this app requests

export function discoverWallets(chainInfo: ChainInfo, timeout?: number): DiscoverySession {
  const manager = WalletManager.configure({ extensions: { enabled: true } });
  return manager.getAvailableWallets({ chainInfo, appId: APP_ID, timeout });
}

export async function initiateConnection(provider: WalletProvider): Promise<PendingConnection> {
  return provider.establishSecureChannel(APP_ID);
}

export function cancelConnection(pending: PendingConnection): void {
  pending.cancel();
}

export async function disconnectProvider(provider: WalletProvider): Promise<void> {
  await provider.disconnect();
}
```

### Wallet Context (State Management)

```typescript
// src/contexts/WalletContext.tsx
import React, { createContext, useContext, useCallback, useRef, useState, useEffect, useLayoutEffect } from 'react';
import type { Wallet } from '@aztec-labs/aztec.js/wallet';
import type { WalletProvider, PendingConnection, DiscoverySession } from '@aztec-labs/wallet-sdk/manager';
import type { AztecAddress } from '@aztec-labs/aztec.js/addresses';
import type { ChainInfo } from '@aztec-labs/aztec.js/account';
import * as walletService from '../services/walletService';

interface WalletContextType {
  wallet: Wallet | null;
  currentAddress: AztecAddress | null;
  isConnected: boolean;
  discoverWallets: (timeout?: number) => DiscoverySession;
  initiateConnection: (provider: WalletProvider) => Promise<PendingConnection>;
  completeConnection: (provider: WalletProvider, wallet: Wallet, address: AztecAddress) => void;
  cancelConnection: (pending: PendingConnection) => void;
  setCurrentAddress: (address: AztecAddress) => void;
  disconnectWallet: () => Promise<void>;
  onWalletDisconnect: (callback: () => void) => () => void;
}

const WalletContext = createContext<WalletContextType | null>(null);

export function WalletProvider({ children, chainInfo }: { children: React.ReactNode; chainInfo: ChainInfo }) {
  const [wallet, setWallet] = useState<Wallet | null>(null);
  const [currentAddress, setCurrentAddress] = useState<AztecAddress | null>(null);
  const providerRef = useRef<WalletProvider | null>(null);
  const disconnectUnsubRef = useRef<(() => void) | null>(null);
  const disconnectCallbacksRef = useRef<Set<() => void>>(new Set());

  const handleUnexpectedDisconnect = useCallback(() => {
    setWallet(null);
    setCurrentAddress(null);
    providerRef.current = null;

    for (const cb of disconnectCallbacksRef.current) {
      try { cb(); } catch {}
    }
  }, []);

  // Compared by value: a new chainInfo object for the same chain must not end an attempt or drop the wallet
  const chainKey = `${chainInfo.chainId}:${chainInfo.version}`;

  const discoverWallets = useCallback(
    (timeout?: number) => walletService.discoverWallets(chainInfo, timeout),
    [chainKey]
  );

  const initiateConnection = useCallback(
    (provider: WalletProvider) => walletService.initiateConnection(provider),
    []
  );

  // Takes a confirmed connection only once its account is chosen, so `wallet` never lacks one
  const completeConnection = useCallback(
    (provider: WalletProvider, connectedWallet: Wallet, address: AztecAddress) => {
      // A previous connection's handler would otherwise clear this one when it disconnects
      disconnectUnsubRef.current?.();
      if (providerRef.current && providerRef.current !== provider) {
        walletService.disconnectProvider(providerRef.current).catch(() => {});
      }
      providerRef.current = provider;
      disconnectUnsubRef.current = provider.onDisconnect(handleUnexpectedDisconnect);
      setWallet(connectedWallet);
      setCurrentAddress(address);
    },
    [handleUnexpectedDisconnect]
  );

  const cancelConnection = useCallback(
    (pending: PendingConnection) => walletService.cancelConnection(pending),
    []
  );

  const disconnectWallet = useCallback(async () => {
    if (disconnectUnsubRef.current) {
      disconnectUnsubRef.current();
      disconnectUnsubRef.current = null;
    }
    const provider = providerRef.current;
    // Cleared before the await, so a connection completed meanwhile is not wiped
    providerRef.current = null;
    setWallet(null);
    setCurrentAddress(null);
    if (provider) await walletService.disconnectProvider(provider);
  }, []);

  // A connected wallet stays on the chain it was discovered on, so a network change drops it
  const chainKeyRef = useRef(chainKey);
  useLayoutEffect(() => {
    if (chainKeyRef.current === chainKey) return;
    chainKeyRef.current = chainKey;
    disconnectWallet().catch(() => {});
  }, [chainKey, disconnectWallet]);

  const onWalletDisconnect = useCallback((callback: () => void) => {
    disconnectCallbacksRef.current.add(callback);
    return () => { disconnectCallbacksRef.current.delete(callback); };
  }, []);

  // Cleanup on unmount
  useEffect(() => {
    return () => {
      disconnectUnsubRef.current?.();
    };
  }, []);

  return (
    <WalletContext.Provider value={{
      wallet,
      currentAddress,
      isConnected: wallet !== null,
      discoverWallets,
      initiateConnection,
      completeConnection,
      cancelConnection,
      setCurrentAddress,
      disconnectWallet,
      onWalletDisconnect,
    }}>
      {children}
    </WalletContext.Provider>
  );
}

export function useWallet() {
  const ctx = useContext(WalletContext);
  if (!ctx) throw new Error('useWallet must be inside WalletProvider');
  return ctx;
}
```

### Onboarding Modal UI (Discovery + Verification + Account Selection)

```typescript
// src/components/OnboardingModal.tsx
import { useState, useEffect, useLayoutEffect, useRef } from 'react';
import type { WalletProvider, PendingConnection } from '@aztec-labs/wallet-sdk/manager';
import { hashToEmoji } from '@aztec-labs/wallet-sdk/crypto';
import type { Aliased, AppCapabilities, Wallet } from '@aztec-labs/aztec.js/wallet';
import type { AztecAddress } from '@aztec-labs/aztec.js/addresses';
import { useWallet } from '../contexts/WalletContext';
import { requestAccounts } from '../services/requestAccounts';  // see "Fallback: requestCapabilities() → getAccounts()"

type Phase =
  | 'discovering'
  | 'verifying'
  | 'requesting'
  | 'request-failed'  // denied, or the wallet failed
  | 'no-accounts'     // granted, but no account shared
  | 'selecting-account'
  | 'connected';

// The modal owns a connection until an account is chosen; only then does the context get it
type Attempt = { provider: WalletProvider; pending?: PendingConnection; wallet?: Wallet; requesting?: boolean };

export function OnboardingModal({ manifest }: { manifest: AppCapabilities }) {
  const { discoverWallets, initiateConnection, completeConnection } = useWallet();
  const [phase, setPhase] = useState<Phase>('discovering');
  const [discoveredWallets, setDiscoveredWallets] = useState<WalletProvider[]>([]);
  const [emojiGrid, setEmojiGrid] = useState<string>('');
  const [accounts, setAccounts] = useState<Aliased<AztecAddress>[]>([]);
  const [requestError, setRequestError] = useState('');
  const [discoveryRun, setDiscoveryRun] = useState(0);
  const [discoveryEnded, setDiscoveryEnded] = useState(false);
  const runRef = useRef(0);
  const providerRunRef = useRef(new WeakMap<WalletProvider, number>());
  const attemptRef = useRef<Attempt | null>(null);

  const endAttempt = () => {
    const attempt = attemptRef.current;
    attemptRef.current = null;
    if (attempt?.wallet) attempt.provider.disconnect().catch(() => {});
    else attempt?.pending?.cancel();
  };

  // A provider gets one handshake, so any failure or mismatch discovers afresh. Ending the attempt here,
  // not in the effect, stops a click in the same tick from confirming a channel the user rejected.
  const restart = () => {
    endAttempt();
    runRef.current += 1;
    setPhase('discovering');
    setDiscoveryRun(n => n + 1);
  };

  // Runs at unmount and on a network change, before any later await resumes. Providers keep the chain they
  // were discovered on; the discovery effect reruns by itself on the new discoverWallets.
  useLayoutEffect(() => () => {
    runRef.current += 1;
    if (!attemptRef.current) return;
    endAttempt();
    setPhase('discovering');
  }, [discoverWallets]);

  useEffect(() => {
    if (phase !== 'discovering') return;

    endAttempt();
    const run = ++runRef.current;
    setDiscoveredWallets([]);
    setDiscoveryEnded(false);
    const discovery = discoverWallets();

    (async () => {
      for await (const provider of discovery.wallets) {
        if (run !== runRef.current) break;
        providerRunRef.current.set(provider, run);
        setDiscoveredWallets(prev => (run === runRef.current ? [...prev, provider] : prev));
      }
      if (run === runRef.current) setDiscoveryEnded(true);
    })();

    return () => {
      runRef.current += 1;  // a later update from this run's iterator is dropped
      discovery.cancel();
    };
  }, [phase, discoveryRun, discoverWallets]);

  // Only a provider from the current run: a stale button may still show an older one
  const handleSelectWallet = async (provider: WalletProvider) => {
    if (attemptRef.current || providerRunRef.current.get(provider) !== runRef.current) return;
    const attempt: Attempt = { provider };
    attemptRef.current = attempt;
    try {
      const pending = await initiateConnection(provider);
      if (attemptRef.current !== attempt) return pending.cancel();
      attempt.pending = pending;
      setEmojiGrid(hashToEmoji(pending.verificationHash));
      setPhase('verifying');
    } catch {
      if (attemptRef.current === attempt) restart();
    }
  };

  const handleVerifyEmojis = async () => {
    const attempt = attemptRef.current;
    const pending = attempt?.pending;
    if (!attempt || !pending) return;
    attempt.pending = undefined;  // taken before the await: a second click finds nothing to confirm
    setPhase('requesting');
    try {
      const wallet = await pending.confirm();
      if (attemptRef.current !== attempt) return void attempt.provider.disconnect().catch(() => {});
      attempt.wallet = wallet;
      // A request that is starting as the wallet disconnects may never settle
      attempt.provider.onDisconnect(() => {
        if (attemptRef.current === attempt) restart();
      });
    } catch {
      if (attemptRef.current === attempt) restart();
      return;
    }
    await requestAccess();
  };

  // Also the user's retry: the channel is already verified, so asking again needs no new handshake
  const requestAccess = async () => {
    const attempt = attemptRef.current;
    if (!attempt?.wallet || attempt.requesting) return;
    attempt.requesting = true;
    setPhase('requesting');
    try {
      const granted = await requestAccounts(attempt.wallet, manifest);
      if (attemptRef.current !== attempt) return;  // endAttempt() has started its disconnect
      if (granted.length === 1) return handleSelectAccount(granted[0].item);
      setAccounts(granted);
      setPhase(granted.length === 0 ? 'no-accounts' : 'selecting-account');
    } catch (error) {
      if (attemptRef.current !== attempt) return;
      if (attempt.provider.isDisconnected()) return restart();
      setRequestError(error instanceof Error ? error.message : String(error));
      setPhase('request-failed');
    } finally {
      attempt.requesting = false;
    }
  };

  const handleSelectAccount = (address: AztecAddress) => {
    const attempt = attemptRef.current;
    if (!attempt?.wallet) return;
    // onDisconnect() does not replay a disconnect that already happened, so check before handing over
    if (attempt.provider.isDisconnected()) return restart();
    attemptRef.current = null;
    completeConnection(attempt.provider, attempt.wallet, address);
    setPhase('connected');
  };

  switch (phase) {
    case 'discovering':
      return (
        <div>
          <h2>Connect Wallet</h2>
          {!discoveryEnded && <p>Looking for wallets...</p>}
          {discoveryEnded && discoveredWallets.length === 0 && <p>No wallets found.</p>}
          {discoveryEnded && <button onClick={restart}>Search Again</button>}
          {discoveredWallets.map(w => (
            <button key={w.id} onClick={() => handleSelectWallet(w)}>
              {w.icon && <img src={w.icon} alt="" />}
              {w.name}
            </button>
          ))}
        </div>
      );

    case 'verifying':
      return (
        <div>
          <h2>Verify Connection</h2>
          <p>Confirm these emojis match your wallet:</p>
          <div className="emoji-grid">
            {/* Display as 3x3 grid */}
            {Array.from(emojiGrid).map((emoji, i) => (
              <span key={i} className="emoji-cell">{emoji}</span>
            ))}
          </div>
          <button onClick={handleVerifyEmojis}>They Match</button>
          <button onClick={restart}>They Don't Match</button>
        </div>
      );

    case 'requesting':
      return (
        <div>
          <p>Approve the request in your wallet...</p>
          <button onClick={restart}>Cancel</button>
        </div>
      );

    case 'request-failed':
      return (
        <div>
          <p>The wallet request failed: {requestError}</p>
          <button onClick={requestAccess}>Try Again</button>
          <button onClick={restart}>Choose Another Wallet</button>
        </div>
      );

    case 'no-accounts':
      return (
        <div>
          <p>You shared no accounts. Select at least one in your wallet.</p>
          <button onClick={requestAccess}>Ask Again</button>
          <button onClick={restart}>Choose Another Wallet</button>
        </div>
      );

    case 'selecting-account':
      return (
        <div>
          <h2>Select Account</h2>
          {accounts.map(account => (
            <button key={account.item.toString()} onClick={() => handleSelectAccount(account.item)}>
              {account.alias || `${account.item.toString().slice(0, 10)}...`}
            </button>
          ))}
        </div>
      );

    case 'connected':
      return null; // Close modal
  }
}
```

---

## Capability Manifest Reference

The capability manifest is how dApps declare **upfront** what permissions they need. This reduces per-operation authorization popups from many to just one initial dialog.

### Capability Types

| Type | Purpose | Wallet Methods |
|------|---------|---------------|
| `accounts` | Access user accounts | `getAccounts()`, `createAuthWit()` |
| `contracts` | Register/query contracts | `registerContract()`, `getContractMetadata()` |
| `contractClasses` | Register contract classes, query their metadata | `registerContractClass()`, `getContractClassMetadata()` |
| `simulation` | Simulate transactions/utilities | `simulateTx()`, `executeUtility()`, `profileTx()` |
| `transaction` | Send transactions | `sendTx()` |
| `data` | Access private data | `getAddressBook()`, `getPrivateEvents()` |

### Scoping with ContractFunctionPattern

```typescript
// Allow any function on a specific contract
{ contract: ammAddress, function: '*' }

// Allow a specific function on a specific contract
{ contract: tokenAddress, function: 'transfer' }

// Allow a function on any contract
{ contract: '*', function: 'balance_of_private' }
```

### Full Manifest Example (DEX App)

```typescript
const manifest: AppCapabilities = {
  version: '1.0',
  metadata: {
    name: 'MyDEX',
    version: '1.0.0',
    description: 'Decentralized exchange on Aztec',
    url: 'https://mydex.example.com',
  },
  capabilities: [
    // Account access
    { type: 'accounts', canGet: true, canCreateAuthWit: true },

    // Contract registration
    {
      type: 'contracts',
      contracts: [ammAddress, tokenAAddress, tokenBAddress, fpcAddress],
      canRegister: true,
      canGetMetadata: true,
    },

    // Simulation (auto-approved after initial grant)
    {
      type: 'simulation',
      utilities: {
        scope: [
          { contract: tokenAAddress, function: 'balance_of_private' },
          { contract: tokenBAddress, function: 'balance_of_private' },
        ],
      },
      transactions: {
        scope: [
          { contract: tokenAAddress, function: 'balance_of_public' },
          { contract: tokenBAddress, function: 'balance_of_public' },
        ],
      },
    },

    // Transaction execution (per-tx approval still required)
    {
      type: 'transaction',
      scope: [
        { contract: ammAddress, function: 'swap_tokens_for_exact_tokens' },
        { contract: ammAddress, function: 'add_liquidity' },
      ],
    },

    // Data access
    {
      type: 'data',
      addressBook: true,
      privateEvents: {
        contracts: [ammAddress],
      },
    },
  ],
};
```

### Capability Manifest Design Guide

#### Versioning

The manifest has a single **top-level** `version` field — only `'1.0'` is currently supported. Individual capabilities do **not** have their own version fields.

```typescript
{
  version: '1.0' as const,  // Manifest format version (only '1.0' supported)
  metadata: {
    name: 'My App',         // What the wallet shows in its permission dialog
    version: '1.0.0',       // Your app version (informational only)
    // ...
  },
}
```

The `typeof CAPABILITY_VERSION` type enforces the literal `'1.0'` — passing any other string is a type error. Import the constant if you prefer:

```typescript
import { CAPABILITY_VERSION } from '@aztec-labs/aztec.js/wallet';
// version: CAPABILITY_VERSION
```

#### `metadata.name` Is Your dApp's Identity

The `metadata.name` is what the wallet displays in its permission dialog and session list. This is how users identify your app — use your product name (e.g., "Human Tech"), not an internal ID (e.g., "aztec-bridge"). The same name should match the `appId` passed to `establishSecureChannel()` / `discoverWallets()`.

#### Build Manifests Dynamically from Config

When contract addresses come from environment config (e.g., different addresses per deployment), build the manifest programmatically instead of hardcoding addresses. This prevents the manifest from drifting when tokens or contracts are added:

```typescript
import { AztecAddress } from '@aztec-labs/aztec.js/addresses'
import type { AppCapabilities } from '@aztec-labs/aztec.js/wallet'
import { STANDARD_AUTH_REGISTRY_ADDRESS } from '@aztec-labs/standard-contracts/auth-registry/constants'
import { L1_TOKENS } from '@/config'

export function buildCapabilityManifest(): AppCapabilities {
  // 6.x has no fromString(). The Unsafe form skips the curve check: for user input, also require `await address.isValid()`
  const tokenAddresses = L1_TOKENS
    .map(t => t.l2TokenContract)
    .filter((addr): addr is string => !!addr)
    .map(addr => AztecAddress.fromStringUnsafe(addr))

  const bridgeAddresses = L1_TOKENS
    .map(t => t.l2BridgeContract)
    .filter((addr): addr is string => !!addr)
    .map(addr => AztecAddress.fromStringUnsafe(addr))

  return {
    version: '1.0' as const,
    metadata: { name: 'My dApp', version: '1.0.0' },
    capabilities: [
      { type: 'accounts', canGet: true },
      // An empty contracts array can break the SDK: include the capability only when there are addresses
      ...(tokenAddresses.length + bridgeAddresses.length > 0
        ? [{ type: 'contracts' as const, contracts: [...tokenAddresses, ...bridgeAddresses], canRegister: true }]
        : []),
      {
        type: 'simulation',
        utilities: {
          scope: tokenAddresses.flatMap(addr => [
            { contract: addr, function: 'balance_of_private' },
          ]),
        },
        transactions: {
          scope: tokenAddresses.flatMap(addr => [
            { contract: addr, function: 'balance_of_public' },
          ]),
        },
      },
      {
        type: 'transaction',
        scope: [
          ...tokenAddresses.flatMap(addr => [
            { contract: addr, function: 'transfer' },
          ]),
          ...bridgeAddresses.flatMap(addr => [
            { contract: addr, function: 'exit_to_l1_public' },
          ]),
          ...(bridgeAddresses.length > 0 ? [{ contract: STANDARD_AUTH_REGISTRY_ADDRESS, function: 'set_authorized' }] : []),
        ],
      },
    ],
  }
}
```

#### Least-Privilege: Scope Functions, Not Wildcards

Prefer `{ contract: addr, function: 'transfer' }` over `{ contract: addr, function: '*' }`. Scoped patterns give the wallet user a clear picture of what the app can do and limit blast radius if the dApp is compromised. The wallet displays each scoped function by name in its permission dialog, which builds user trust.

Reserve wildcards (`'*'`) only for development/testing. In production, enumerate every function your app calls.

#### `canCreateAuthWit` — Only When You Need Cross-Contract Calls

Set `canCreateAuthWit: true` on the accounts capability **only** if your app creates authorization witnesses (e.g., allowing a bridge contract to call `token.burn_private` on the user's behalf; a public call such as `burn_public` is approved by a transaction instead, see "L2 to L1 Exit (Burn + Withdraw)"). Most read-only or simple transfer dApps don't need this. Requesting it when unnecessary makes the permission dialog look more invasive.

#### Fallback: `requestCapabilities()` → `getAccounts()`

Fall back to `getAccounts()` only when the wallet does not implement `requestCapabilities()`. A denial or a grant with zero accounts is the user's answer: `getAccounts()` would ask them again through a second dialog. Surface those instead, and ask again only when the user chooses to.

```typescript
// src/services/requestAccounts.ts
import type { AztecAddress } from '@aztec-labs/aztec.js/addresses';
import type { Aliased, AppCapabilities, GrantedAccountsCapability, Wallet } from '@aztec-labs/aztec.js/wallet';

// The SDK has no error code for this. BaseWallet's default throws 'Not implemented', and the providers wrap a wallet's
// error as new Error(jsonStringify(error)), so only a substring matches. Recheck the text on each SDK bump.
function isRequestCapabilitiesUnsupported(error: unknown): boolean {
  return error instanceof Error && error.message.includes('Not implemented');
}

// Returns [] when the user shares no account; throws on a denial or any other failure
export async function requestAccounts(wallet: Wallet, manifest: AppCapabilities): Promise<Aliased<AztecAddress>[]> {
  try {
    const capabilities = await wallet.requestCapabilities(manifest);
    const accountsCap = capabilities.granted.find((c): c is GrantedAccountsCapability => c.type === 'accounts');
    return accountsCap?.accounts ?? [];
  } catch (error) {
    if (!isRequestCapabilitiesUnsupported(error)) throw error;
    return wallet.getAccounts();
  }
}
```

The fallback keeps the app compatible with wallets that haven't implemented the capability protocol. The app still works there: it just won't get pre-authorized permissions and may see more per-operation popups.

#### The Capability Response Tells You What Was Actually Granted

`requestCapabilities()` returns `WalletCapabilities` with a `granted` array. The wallet may grant a **subset** of what you requested (e.g., user deselected some accounts, or the wallet doesn't support data access). Always check what was actually granted rather than assuming your full request was approved:

```typescript
const capabilities = await wallet.requestCapabilities(manifest)

// Check what simulation scope was actually granted
const simCap = capabilities.granted.find(c => c.type === 'simulation')
if (!simCap?.utilities?.scope?.length) {
  console.warn('Simulation not granted — balance queries will prompt per-call')
}
```

---

## Wallet Interface Methods (Complete Reference)

Once connected, the `Wallet` object exposes these methods:

### Account & Authorization

```typescript
// Request capabilities (permissions) from the wallet
const capabilities: WalletCapabilities = await wallet.requestCapabilities(manifest);

// Get the granted accounts (after requestCapabilities())
const accounts: Aliased<AztecAddress>[] = await wallet.getAccounts();

// Create an authorization witness (for cross-contract calls)
const authWit: AuthWitness = await wallet.createAuthWit(fromAddress, messageHashOrIntent);

// Get the wallet's address book (aliased addresses)
const addressBook: Aliased<AztecAddress>[] = await wallet.getAddressBook();

// Get chain info
const chainInfo: ChainInfo = await wallet.getChainInfo();
```

### Transaction Execution

```typescript
// Send a transaction
const { receipt } = await wallet.sendTx(executionPayload, {
  from: accountAddress,
  // Optional: wait options
});

// Simulate a transaction (dry run)
const simResult = await wallet.simulateTx(executionPayload, {
  from: accountAddress,
});

// Profile a transaction (detailed gas/timing info)
const profileResult = await wallet.profileTx(executionPayload, {
  from: accountAddress,
  profileMode: 'execution-steps',  // required: 'gates' | 'execution-steps' | 'full'
});

// Execute a utility function (unconstrained / view call); scopes are the accounts whose private state it may read
const result = await wallet.executeUtility(functionCall, {
  scopes: [accountAddress],
});

// Batch multiple operations: each entry names a Wallet method and its arguments
const batchResults = await wallet.batch([
  { name: 'getChainInfo', args: [] },
  { name: 'executeUtility', args: [functionCall, { scopes: [accountAddress] }] },
]);
```

### Contract Management

```typescript
// Register a contract (instance + optional artifact)
await wallet.registerContract(contractInstance, contractArtifact);

// Register a sender, so the wallet finds private notes and events that address sends
await wallet.registerSender(address, 'optional-alias');

// Register a contract class's artifact without an instance
await wallet.registerContractClass(contractArtifact);

// Get contract metadata
const metadata = await wallet.getContractMetadata(contractAddress);

// Get contract class metadata
const classMetadata = await wallet.getContractClassMetadata(classId);
```

### Events

```typescript
// Get private events from a contract
const events = await wallet.getPrivateEvents(eventMetadataDefinition, {
  contractAddress,
  scopes: [accountAddress],  // accounts whose private events to return
  fromBlock,                 // optional, inclusive
  toBlock,                   // optional, exclusive
});
```

---

## PART 2: Wallet Extension Development

This section covers building a wallet that implements the provider side of the protocol.

### Content Script (Pure Relay)

The content script should be a minimal relay with no business logic:

```typescript
// content-script.ts
import { ContentScriptConnectionHandler } from '@aztec-labs/wallet-sdk/extension/handlers';

const handler = new ContentScriptConnectionHandler({
  sendToBackground: (message) => browser.runtime.sendMessage(message),
  addBackgroundListener: (listener) => {
    browser.runtime.onMessage.addListener(listener);
  },
});

handler.start();
```

### Background Script (Connection Handler)

The background script manages discovery, sessions, and message routing:

```typescript
// background.ts
import {
  BackgroundConnectionHandler,
  type BackgroundConnectionConfig,
  type BackgroundTransport,
  type BackgroundConnectionCallbacks,
  type PendingDiscovery,
  type ActiveSession,
} from '@aztec-labs/wallet-sdk/extension/handlers';
import type { WalletMessage, WalletResponse } from '@aztec-labs/wallet-sdk/types';

// Configure your wallet identity
const config: BackgroundConnectionConfig = {
  walletId: 'my-wallet',
  walletName: 'My Wallet',
  walletVersion: '1.0.0',
  walletIcon: chrome.runtime.getURL('icon.png'),
  logger: console,  // required; NOOP_LOGGER from '@aztec-labs/wallet-sdk/types' discards everything
};

// Set up transport layer
const transport: BackgroundTransport = {
  sendToTab: (tabId, message) => {
    chrome.tabs.sendMessage(tabId, message);
  },
  addContentListener: (handler) => {
    chrome.runtime.onMessage.addListener((message, sender) => {
      handler(message, sender);  // the SDK reads sender.tab.id and sender.tab.url, and drops a message without a tab id
    });
  },
};

// Define callbacks for wallet events
const callbacks: BackgroundConnectionCallbacks = {
  onPendingDiscovery: (discovery: PendingDiscovery) => {
    // A dApp wants to connect
    // Show notification badge, open popup, etc.
    console.log(`Connection request from ${discovery.origin} (app: ${discovery.appId})`);

    // The values arrive as hex strings, not Fr. Never answer for a network the wallet does not serve.
    if (!supportsChain(discovery.chainInfo)) {
      handler.rejectDiscovery(discovery.requestId);
      return;
    }

    // Auto-approve or show UI for user approval:
    handler.approveDiscovery(discovery.requestId);
    // OR: handler.rejectDiscovery(discovery.requestId);
  },

  onSessionEstablished: (session: ActiveSession) => {
    // ECDH key exchange complete, encrypted channel ready
    // Show verification hash to user
    console.log(`Session established: ${session.sessionId}`);
    console.log(`Verification hash: ${session.verificationHash}`);
  },

  onSessionTerminated: (sessionId: string) => {
    // Session ended (dApp disconnected or tab closed)
    console.log(`Session terminated: ${sessionId}`);
  },

  onWalletMessage: async (session: ActiveSession, message: WalletMessage) => {
    // Decrypted message from dApp received
    // Route to your wallet logic and send response
    try {
      const result = await handleWalletMethod(message.type, message.args, session);
      const response: WalletResponse = {
        messageId: message.messageId,
        result,
        walletId: config.walletId,
      };
      await handler.sendResponse(session.sessionId, response);
    } catch (error) {
      const response: WalletResponse = {
        messageId: message.messageId,
        error: error instanceof Error ? error.message : 'Unknown error',
        walletId: config.walletId,
      };
      await handler.sendResponse(session.sessionId, response);
    }
  },
};

// Create and initialize handler
const handler = new BackgroundConnectionHandler(config, transport, callbacks);
handler.initialize();

// Management APIs
handler.getPendingDiscoveries();    // List pending connection requests
handler.getActiveSessions();        // List active encrypted sessions
handler.getSession(sessionId);      // Get specific session
handler.terminateSession(sessionId); // Disconnect a session
handler.terminateForTab(tabId);     // Disconnect all sessions from a tab
handler.clearAll();                 // Disconnect everything
```

### Implementing BaseWallet (Wallet Logic)

For the actual wallet operations, extend `BaseWallet`:

```typescript
// wallet-implementation.ts
import { BaseWallet } from '@aztec-labs/wallet-sdk/base-wallet';
import type { PXE } from '@aztec-labs/pxe/server';
import type { AztecNode } from '@aztec-labs/aztec.js/node';
import type { Account } from '@aztec-labs/aztec.js/account';
import { AztecAddress } from '@aztec-labs/aztec.js/addresses';
import type { Aliased } from '@aztec-labs/aztec.js/wallet';

class MyWallet extends BaseWallet {
  private accounts: Map<string, Account> = new Map();

  constructor(pxe: PXE, node: AztecNode) {
    super(pxe, node);
  }

  // Required: resolve address to account (for signing)
  protected async getAccountFromAddress(address: AztecAddress): Promise<Account> {
    const account = this.accounts.get(address.toString());
    if (!account) throw new Error(`Account not found: ${address}`);
    return account;
  }

  // Required: list available accounts
  async getAccounts(): Promise<Aliased<AztecAddress>[]> {
    return Array.from(this.accounts.entries()).map(([addr, _]) => ({
      item: AztecAddress.fromStringUnsafe(addr),
      alias: 'My Account',  // Required: the name dApps show for the account
    }));
  }

  // An external wallet must also override requestCapabilities(): BaseWallet's default throws 'Not implemented'
}
```

---

## Emoji Verification System

The SDK includes a 256-emoji alphabet for visual MITM verification.

```typescript
import { hashToEmoji, DEFAULT_EMOJI_GRID_SIZE } from '@aztec-labs/wallet-sdk/crypto';

// Convert verification hash to emojis
const emojis = hashToEmoji(verificationHash);
// Returns 9 emojis (DEFAULT_EMOJI_GRID_SIZE = 9) for a 3x3 grid

// Custom grid size
const smallGrid = hashToEmoji(verificationHash, 4);  // 2x2 grid

// Display as grid (CSS)
// .emoji-grid {
//   display: grid;
//   grid-template-columns: repeat(3, 1fr);
//   gap: 8px;
//   font-size: 2rem;
// }
```

**Security**: 9 emojis from a 256-character alphabet = 72 bits of entropy, making brute-force infeasible.

---

## Error Handling Best Practices

```typescript
// Connection errors
// IMPORTANT: establishSecureChannel() is stateful — never retry on the same provider.
// The ECDH handshake has a hard timeout (MITM defense): 2s for extensions, 15s per step for web wallets. If it fails, start fresh discovery.
try {
  const pending = await provider.establishSecureChannel('My dApp');
} catch (error) {
  const message = error instanceof Error ? error.message : String(error);
  if (/timeout|timed out/.test(message)) {
    // ECDH handshake timed out. Most likely cause: called twice on same provider.
    // Do NOT retry — start a fresh discovery instead.
  } else if (message.includes('rejected')) {
    // Wallet rejected the connection
  }
}

// Transaction errors
try {
  const { receipt } = await wallet.sendTx(payload, opts);
} catch (error) {
  const message = error instanceof Error ? error.message : String(error);
  if (message.includes('Simulation failed')) {
    // Transaction would revert - show simulation error
  } else if (message.includes('User denied') || message.includes('rejected')) {
    // User rejected in wallet
  } else if (message.includes('Insufficient')) {
    // Not enough balance/gas
  }
}

// Disconnection handling
provider.onDisconnect(() => {
  // Always handle unexpected disconnects gracefully
  // Reset state, show reconnect UI, etc.
});
```

---

## Key Patterns from Reference Implementation

### 1. Context Layering (Recommended)

```
NetworkProvider          ← Network selection
  └── WalletProvider     ← Wallet instance & connection state
    └── ContractsProvider ← Contract registration & interaction
      └── AppProvider     ← App-specific logic
```

### 2. Refs for Provider Cleanup

Always use refs for disconnect unsubscribe functions to avoid stale closures:

```typescript
const disconnectUnsubRef = useRef<(() => void) | null>(null);

// On connect
disconnectUnsubRef.current = provider.onDisconnect(handleDisconnect);

// On disconnect or unmount
disconnectUnsubRef.current?.();
disconnectUnsubRef.current = null;
```

### 3. Discovery as Streaming

Show wallets to users as they're discovered rather than waiting for the timeout:

```typescript
const discovery = discoverWallets(chainInfo);

// Stream results to UI
for await (const provider of discovery.wallets) {
  updateUI(prev => [...prev, provider]);
}
```

### 4. Always Offer Embedded Wallet Fallback

Show an "Continue without wallet" option while discovering wallets:

```typescript
// While discovering external wallets, show embedded option
<button onClick={useEmbeddedWallet}>Continue without external wallet</button>

// Meanwhile, discovered wallets appear as they respond
{discoveredWallets.map(w => <WalletOption key={w.id} wallet={w} />)}
```

---

## Architecture & UX Patterns (from production dApps)

These patterns emerged from building production dApps and represent non-obvious architectural decisions that save significant debugging time.

### 1. The Connection Lifecycle is Six Distinct Phases

A common mistake is treating connection as binary (disconnected/connected). In practice, the UI needs to handle **six distinct phases** to avoid confusing UX:

```typescript
type WalletConnectionPhase =
  | 'idle'           // No connection in progress
  | 'discovering'    // Broadcasting discovery, waiting for wallets
  | 'selecting'      // Multiple wallets found, user picks one
  | 'verifying'      // Emoji grid shown, awaiting user confirmation
  | 'requesting'     // Channel confirmed, requestCapabilities() in flight
  | 'account-select' // Capabilities granted, user picks which account
  | 'connected'      // Ready to transact
```

Each phase needs its own UI treatment. The `requesting` phase in particular needs a spinner — `requestCapabilities()` can take several seconds while the wallet shows its permission dialog.

### 2. Separate Channel Verification from Account Selection

**Wrong:** Emoji verification → extract account → done (conflates security with selection)
**Right:** Emoji verification → request capabilities → parse accounts → let user choose

The emoji grid verifies the **secure channel** (anti-MITM), not the account. After verification:
1. Call `wallet.requestCapabilities(manifest)` — this is where the wallet shows its permission/account dialog
2. Parse the granted accounts from the capability response
3. If 1 account → auto-select (no extra UI, seamless)
4. If >1 accounts → show account selector modal
5. If 0 accounts → say so and let the user ask again (never call `getAccounts()` instead)

This separation means **account switching never re-verifies** — the `Wallet` session persists, only the adapter rebuilds.

### 3. Simulation Capabilities: utility vs transaction Scope

`.simulate()` sends a **utility** function to `wallet.executeUtility()`, which the wallet checks against `utilities.scope`, and every other function, public or private, to `wallet.simulateTx()`, which it checks against `transactions.scope`:

| Function | Simulation Type | Manifest Location | Why |
|----------|----------------|-------------------|-----|
| `balance_of_private` | Utility | `simulation.utilities.scope` | A utility (`unconstrained`) function, no transaction context |
| `balance_of_public` | Transaction | `simulation.transactions.scope` | A public function, simulated as a transaction |

**Common mistake:** Putting all balance queries under `simulation.utilities`. The wallet will reject `balance_of_public` as unauthorized because it's classified as a transaction simulation internally.

```typescript
// WRONG — balance_of_public will fail
{
  type: 'simulation',
  utilities: {
    scope: [
      { contract: tokenAddress, function: 'balance_of_private' },
      { contract: tokenAddress, function: 'balance_of_public' },  // Wrong scope!
    ],
  },
}

// RIGHT — split by function type
{
  type: 'simulation',
  utilities: {
    scope: [
      { contract: tokenAddress, function: 'balance_of_private' },
    ],
  },
  transactions: {
    scope: [
      { contract: tokenAddress, function: 'balance_of_public' },
    ],
  },
}
```

**Rule of thumb:** Utility functions → utility scope. Everything else, private or public → transaction scope.

### 4. Disconnect Handler Grace Period (HMR/Fast Refresh)

In development, HMR/Fast Refresh can trigger false disconnect events from the wallet provider. Add a grace period before treating disconnects as real:

```typescript
const DISCONNECT_GRACE_MS = 1000

provider.onDisconnect(() => {
  setTimeout(() => {
    // The user may have connected another wallet meanwhile
    if (providerRef.current === provider && provider.isDisconnected()) {
      disconnectWallet()
    }
  }, DISCONNECT_GRACE_MS)
})
```

### 5. Wallet Adapter Cache Invalidation via Query Key

When using React Query (or similar) to cache wallet adapters, include the **account address** and a **connection id** (a `crypto.randomUUID()` per completed connection; a counter can restart while the query cache survives) in the query key. This way, switching accounts or reconnecting automatically invalidates the old adapter and rebuilds it — no manual cache clearing needed. Without the id, reconnecting with the same account reuses an adapter bound to the disconnected wallet:

```typescript
const { data: adapter } = useQuery({
  queryKey: ['walletAdapter', loginMethod, connectionId, accountAddress],
  queryFn: () => createWalletAdapter(context),
  enabled: !!loginMethod && !!sdkWallet && !!accountAddress,
  staleTime: Infinity,
})
```

### 6. Use Selected Account in Adapter, Not `getAccounts()[0]`

**Wrong:** `createWalletAdapter()` calls `wallet.getAccounts()` and blindly uses `[0]`. This ignores the user's account selection and breaks multi-account wallets.

**Right:** Pass the already-selected account address through context:

```typescript
export async function createWalletAdapter(context: WalletContext) {
  // No getAccounts() fallback: a missing account can mean the user denied the request or shared none
  if (!context.aztecAccount?.address) throw new Error('No account selected')
  const account = AztecAddress.fromStringUnsafe(context.aztecAccount.address.toString())
  // ... build adapter with explicit account
}
```

### 7. Account Switching UX: Inline in Dropdown, Not a Modal

For switching accounts after initial connection, listing accounts directly in the wallet's header dropdown is better UX than opening a separate modal. A modal needs careful positioning (it's outside the main content area) and adds an unnecessary interaction layer. The dropdown is contextual and immediate.

### 8. Guard Against Concurrent Flow Operations

Discovery and confirmation are async and can be triggered multiple times (double-click, HMR replay, React strict mode). Use module-level guards:

```typescript
let isDiscoveryInProgress = false
let isConfirmInProgress = false

startDiscovery: async () => {
  if (isDiscoveryInProgress) return
  isDiscoveryInProgress = true
  try { /* ... */ } finally { isDiscoveryInProgress = false }
},

confirmConnection: async () => {
  if (isConfirmInProgress) return
  isConfirmInProgress = true
  try { /* ... */ } finally { isConfirmInProgress = false }
},
```

---

## Common Bridge Patterns (L1-L2)

Many Aztec dApps are bridges. Here are the key wallet-sdk patterns for bridge flows, based on production implementations (e.g. Holonym).

### L1 to L2 Claim (after depositing on L1)

```typescript
// After L1 deposit is confirmed and L2 has synced the message:
const bridge = Contract.at(bridgeAddress, BridgeArtifact, wallet);

const { receipt } = await bridge.methods
  .claim_public(          // or claim_private for private deposits
    recipientAddress,     // AztecAddress of recipient on L2
    amount,               // bigint
    claimSecret,          // Fr - generated during L1 deposit
    messageLeafIndex,     // bigint - from L1 deposit receipt
  )
  .send({ from: accountAddress });
```

### L2 to L1 Exit (Burn + Withdraw)

This requires an authwit because the bridge contract calls `burn_public` on the token contract on behalf of the user. `burn_public` runs in public, where only the auth registry is checked, so the approval is a public authwit set by its own transaction; a witness from `wallet.createAuthWit()` cannot satisfy it:

```typescript
import { Fr } from '@aztec-labs/aztec.js/fields';
import { SetPublicAuthwitContractInteraction } from '@aztec-labs/aztec.js/authorization';

const token = Contract.at(tokenAddress, TokenArtifact, wallet);
const bridge = Contract.at(bridgeAddress, BridgeArtifact, wallet);

// Generate a unique nonce for the authwit
const authwitNonce = Fr.random();

const setAuthwit = await SetPublicAuthwitContractInteraction.create(
  wallet,
  accountAddress,
  { caller: bridgeAddress, action: token.methods.burn_public(accountAddress, amount, authwitNonce) },
  true,
);
await setAuthwit.send();

// Execute the exit (bridge will call burn_public internally)
const { receipt } = await bridge.methods
  .exit_to_l1_public(
    l1RecipientAddress,   // EthAddress on L1
    amount,               // bigint
    EthAddress.ZERO,      // callerOnL1: zero lets anyone execute the L1 withdrawal
    authwitNonce,         // Must match the authwit nonce
  )
  .send({ from: accountAddress });

// After L2 tx is proven, withdraw on L1 using the L1 portal contract
```

### Waiting for Block Sync / Proof

```typescript
import { waitForProven } from '@aztec-labs/aztec.js/contracts';
import { waitForL1ToL2MessageReady } from '@aztec-labs/aztec.js/messaging';
import { createAztecNodeClient } from '@aztec-labs/aztec.js/node';

const node = createAztecNodeClient(nodeUrl);

// Wait for L2 to insert the L1 message (for L1→L2 claims)
await waitForL1ToL2MessageReady(node, messageHashFr, { timeoutSeconds: 600 });

// Wait for the transaction's block to be proven (for L2→L1 withdrawals); timeout in seconds, default 600
await waitForProven(node, receipt, { provenTimeout: 3600 });
```

---

## Gotchas & Lessons Learned (from real integration)

### ChainInfo: correct values AND correct types

`ChainInfo` has two pitfalls — wrong **types** and wrong **values**:

**Types**: `ChainInfo` expects `{ chainId: Fr, version: Fr }`, not numbers or Promises. You must wrap in `Fr`:

```typescript
// WRONG — passes Promise objects, wallet sees "[object Object]"
const chainInfo = { chainId: node.getChainId(), version: node.getVersion() };

// WRONG — passes numbers, wallet may reject or misinterpret
const chainInfo = { chainId: await node.getChainId(), version: await node.getVersion() };

// CORRECT
const [chainId, version] = await Promise.all([node.getChainId(), node.getVersion()]);
const chainInfo = { chainId: new Fr(chainId), version: new Fr(version) };
```

**Values**: `chainId` is the **L1 chain ID** (e.g. `11155111` for Sepolia), NOT the L2/Aztec chain ID. `version` is the **rollup version** (e.g. `615022430` for devnet), NOT `0` or an arbitrary value. These must match what the wallet extension expects — mismatched values cause wallets to silently ignore discovery broadcasts or fail to connect.

```typescript
// WRONG — L2 chain ID, not L1
const chainInfo = { chainId: new Fr(604129785), version: new Fr(0) };

// CORRECT — L1 chain ID + rollup version from deployments config
import { L1_CHAIN_ID, ROLLUP_VERSION } from '@/config';
const chainInfo = { chainId: new Fr(L1_CHAIN_ID), version: new Fr(ROLLUP_VERSION) };
// e.g. L1_CHAIN_ID = 11155111 (Sepolia), ROLLUP_VERSION = 615022430
```

If you have access to an Aztec node, you can fetch these dynamically:
```typescript
const nodeInfo = await node.getNodeInfo();
const chainInfo = { chainId: new Fr(nodeInfo.l1ChainId), version: new Fr(nodeInfo.rollupVersion) };
```

### Account objects are `{ alias, item }` wrappers

The SDK contract for `wallet.getAccounts()` and for the accounts granted by `requestCapabilities()` is `Aliased<AztecAddress>`: `{ alias: string, item: AztecAddress }`. The SDK's wallet providers check every response against that schema, so code against it and read `account.item`.

**Critical**: `.item` is an `AztecAddress` object, NOT a string, even though `JSON.stringify()` shows it as a hex string (via `toJSON()`). `AztecAddress` and `Fr` give their `0x` hex string from both `toString()` and `toJSON()`; the wrapper does not: it gives `"[object Object]"`. Unwrap before you interpolate or call `String()`.

Only addresses from **outside the wallet-sdk** (app state, URLs, legacy injected wallets) come in other shapes. Normalize those for display with a helper, and never use it on wallet-sdk accounts:

```typescript
// For addresses from outside the wallet-sdk only
function extractAddress(a: any): string {
  if (typeof a === 'string') return a;
  // A wrapper's .item or .address (e.g. CompleteAddress) is an AztecAddress object, not a string
  const inner = a?.item ?? a?.address;
  if (inner) return extractAddress(inner);
  return a.toString();
}
```

### `requestCapabilities` MUST be the primary flow for external wallets

**Critical**: After `confirm()`, call `requestCapabilities()` FIRST — not `getAccounts()` directly. External wallets (like Aztec Keychain / demo-wallet) expect the capabilities-first flow:

- `requestCapabilities()` shows a **single comprehensive dialog** where the user selects accounts AND grants simulation/transaction permissions. The account selection is properly packaged and persisted.
- `getAccounts()` directly triggers a **bare standalone authorization dialog** that has bugs — particularly with multi-account wallets, it fails with `"Authorization response missing account data"` because the dialog doesn't properly package the account selection into the response.

The capabilities-first flow also reduces authorization friction: subsequent `simulateTx`, `sendTx`, etc. calls are auto-approved based on the granted capabilities instead of showing individual permission dialogs.

Fall back to `getAccounts()` only for a wallet that doesn't implement `requestCapabilities()`, never after a denial or a zero-account grant. `requestAccounts()` in "Fallback: `requestCapabilities()` → `getAccounts()`" does this.

**Best practice: use scoped capabilities** — declare exactly which contract functions your app needs instead of wildcards. This gives users a clear picture of permissions and limits blast radius. See the DEX example above for the recommended pattern. Use `ContractFunctionPattern` (`{ contract: AztecAddress, function: string }`) for each allowed function — one entry per function, not a methods array.

```typescript
const wallet = await pendingConnection.confirm();

// Scoped capabilities: accounts + specific permissions
const manifest: AppCapabilities = {
  version: '1.0',
  metadata: {
    name: 'My dApp',
    version: '1.0.0',
    description: 'App description',
    url: window.location.origin,
  },
  capabilities: [
    { type: 'accounts', canGet: true },
    // Scope to the specific contracts your app interacts with
    { type: 'contracts', contracts: [tokenAddress, bridgeAddress], canRegister: true },
    {
      type: 'simulation',
      utilities: {
        scope: [
          { contract: tokenAddress, function: 'balance_of_private' },
        ],
      },
      transactions: {
        scope: [
          { contract: tokenAddress, function: 'balance_of_public' },
        ],
      },
    },
    {
      type: 'transaction',
      scope: [
        { contract: tokenAddress, function: 'transfer' },
        { contract: bridgeAddress, function: 'claim_public' },
      ],
    },
  ],
};

// Throws on a denial: show the error and let the user retry. An empty array means no account was shared.
const accounts = await requestAccounts(wallet, manifest);
```

> **Note on wildcards**: The SDK types accept `'*'` as `scope` value for simulation/transaction capabilities (e.g. `scope: '*'`), but scoped patterns are strongly preferred for production apps. Only use wildcards during prototyping.

### Don't send empty `contracts` array in capabilities

Sending `{ type: 'contracts', contracts: [] }` can cause internal SDK errors. Only include the `contracts` capability when you have actual contract addresses to register.

### `WalletProvider.icon` may be undefined

Not all wallet extensions provide an icon. Always guard:

```typescript
if (provider.icon) {
  iconEl.src = provider.icon;
  iconEl.classList.remove('hidden');
}
```

### Show "Connect External" button early

Don't gate the external wallet button on embedded wallet readiness. External wallets bring their own PXE — they work independently of the Aztec node. Show the button as soon as the page loads (or after service checks), not after embedded wallet init succeeds.

### Understanding the two timeouts: discovery vs ECDH handshake

The wallet-sdk has **two distinct timeout windows** that serve different purposes:

1. **Discovery timeout (60s, configurable)** — How long to broadcast `aztec-wallet-discovery` and wait for wallet extensions to respond. This is intentionally long to accommodate slow extension startups, multiple wallets, etc. Default: 60000ms. Don't shorten this significantly.

2. **ECDH handshake timeout (2s for extensions, not configurable)** — The key exchange during `establishSecureChannel()`. This is intentionally short as a MITM defense: a legitimate wallet extension responds near-instantly over the MessagePort, so 2s is generous. If this times out, it usually means the provider reference is stale or corrupted, not that the wallet is slow. A web wallet, loaded in an iframe, gets 15s for each step instead.

### Discovery timing: use `onWalletDiscovered` with a grace-then-connect pattern

**Critical**: Do NOT `for await` over `discovery.wallets` and then connect — by the time the full discovery timeout expires (60s), the provider's key exchange state may be stale and `establishSecureChannel()` will fail with "Key exchange timeout".

Instead, use `onWalletDiscovered` to show wallets in real-time, with a short grace period for additional wallets before auto-selecting:

```typescript
// WRONG — waits full timeout, provider may go stale
const discovery = discoverWallets({ timeout: 60000, onWalletDiscovered: (p) => wallets.push(p) });
for await (const provider of discovery.wallets) { allProviders.push(provider); }
await selectWallet(allProviders[0]); // provider could be stale

// CORRECT — connect shortly after wallet is discovered
const run = ++discoveryGeneration;  // module-level counter: a newer discovery makes this one obsolete
const wallets: WalletProvider[] = [];
set({ discoveredWallets: [] });
const result = await new Promise<WalletProvider[]>((resolve) => {
  let graceTimer: ReturnType<typeof setTimeout> | null = null;
  discoverWallets({
    timeout: 60000,
    onWalletDiscovered: (provider) => {
      if (run !== discoveryGeneration) return;
      wallets.push(provider);
      set({ discoveredWallets: [...wallets] });
      // Short grace period for additional wallets, then resolve
      if (graceTimer) clearTimeout(graceTimer);
      graceTimer = setTimeout(() => resolve([...wallets]), 2000);
    },
  });
  // Fallback if no wallets found after full timeout + buffer
  setTimeout(() => resolve([]), 62000);
});
// The user may have clicked a wallet during the grace period (see the next gotcha), or discovery restarted
const currentPhase = get().walletConnectionPhase;
if (run !== discoveryGeneration || (currentPhase !== 'discovering' && currentPhase !== 'selecting')) return;
if (result.length === 1) {
  await selectWallet(result[0]); // connects while provider is fresh
} else if (result.length > 1) {
  set({ walletConnectionPhase: 'selecting' });
} else {
  set({ walletConnectionPhase: 'idle' });
}
```

### Race condition: discovery grace timer vs user interaction

**Critical**: If the UI shows discovered wallets during the grace period and the user clicks one (calling `selectWallet`), the grace timer will STILL fire, and the code after the `await` will call `selectWallet` a **second time** on the same provider. This corrupts the in-flight ECDH handshake (calling `establishSecureChannel()` twice on the same provider is destructive) and causes "Key exchange timeout".

**The fix**: After the discovery Promise resolves, check if the connection flow has already advanced past the discovery phase. If the user already clicked a wallet, bail out:

```typescript
// After discovery Promise resolves:
if (run !== discoveryGeneration) return;  // a newer discovery owns the state below
isDiscoveryInProgress = false;
activeDiscoverySession = null;

// CRITICAL: If user already clicked a wallet while grace timer was running,
// the phase has moved past 'discovering'. Don't call selectWallet again.
const currentPhase = get().walletConnectionPhase;
if (currentPhase !== 'discovering' && currentPhase !== 'selecting') {
  return; // connection already in progress — don't interfere
}

if (result.length === 1) {
  await get().selectWallet(result[0]);
} else if (result.length > 1) {
  set({ walletConnectionPhase: 'selecting' });
}
```

**Key insight**: `establishSecureChannel()` is stateful — it initiates an ECDH key exchange that maintains internal state on the provider object. Calling it twice on the same provider corrupts the handshake. Never retry or double-call it; if it fails, the user must start a fresh discovery.

### COOP/COEP headers required for `Contract.at()` and `.simulate()`

`Contract.at(addr, artifact, wallet).methods.fn().simulate()` needs **Barretenberg WASM locally** for function selector hashing and ABI encoding — even though the actual simulation runs in the wallet extension. The WASM binary uses threading/atomics that require `SharedArrayBuffer`, which is only available in cross-origin isolated contexts.

Add these headers to your web server (Next.js `headers()`, Vite `server.headers`, etc.):

```
Cross-Origin-Opener-Policy: same-origin
Cross-Origin-Embedder-Policy: credentialless
```

Use `credentialless` (not `require-corp`) for COEP to allow cross-origin iframes (e.g., WaaP/WalletConnect iframes) to load.

**Note**: `COOP: same-origin` may break popup-based auth flows (Google login, social login) because `window.opener` is nullified for cross-origin popups. If your app uses popup-based L1 wallet auth, test this carefully.

**Critical**: `COOP: same-origin` also **breaks cross-origin iframe communication via `postMessage`**. If your app embeds an L1 wallet via iframe (e.g., WaaP/Silk at `waap.xyz`), the iframe's `postMessage` calls will be silently blocked, causing "Wallet ping timed out" errors. Browsers do **not** auto-enable `SharedArrayBuffer` on `localhost` — cross-origin isolation is required in dev too. Set `COOP: same-origin` + a `COEP` policy on BOTH the dev server (Vite `server.headers` *and* `preview.headers`) and in production (a host `_headers` file), and assert `crossOriginIsolated === true` at runtime. When `COOP: same-origin` conflicts with an embedded cross-origin iframe wallet, your options are: `COEP: credentialless` (lighter than `require-corp` — keeps isolation while letting cross-origin subresources load without sending CORP), a service-worker proxy to establish isolation, or isolating the Barretenberg WASM in its own cross-origin-isolated iframe.

**Without these headers**: contract calls crash with `proc_exit` in `BarretenbergWasmMain.init` → `BarretenbergSync.new`. The error looks like:
```
Error at proc_exit (index.js:37:27)
  at BarretenbergWasmMain.init → BarretenbergWasmSyncBackend.new → BarretenbergSync.new
```

### Register contracts with PXE before simulate/send

The wallet extension's PXE does not know about your app's contracts until you register them. Without registration, you'll get:
```
Cannot run function 0x... on 0x...: the contract is not registered.
```

Fetch the `ContractInstanceWithAddress` from the Aztec node, then register with the wallet:

```typescript
import { aztecNode } from './aztec'; // createAztecNodeClient(nodeUrl)

async function registerContractWithWallet(
  wallet: Wallet,
  address: AztecAddress,
  artifact: ContractArtifact,
) {
  const instance = await aztecNode.getContract(address);
  if (instance) {
    await wallet.registerContract(instance, artifact);
  }
}
```

Do this **once** during adapter initialization — not on every call. Good pattern: register token + bridge contracts when the wallet adapter is first created, cache the adapter.

### `createAuthWit` uses `call` (not `action`), and needs `getFunctionCall()`

The second parameter of `wallet.createAuthWit()` accepts `CallIntent`, which has a `call` field (not `action`). The `call` field expects a `FunctionCall`, not a `ContractFunctionInteraction`:

```typescript
// WRONG — 'action' doesn't exist on CallIntent
await wallet.createAuthWit(account, { caller: bridgeAddr, action: token.methods.burn_private(...) });

// CORRECT — use 'call' with getFunctionCall(), and pass the witness to the transaction that consumes it
const nonce = Fr.random();
const functionCall = await token.methods.burn_private(account, amount, nonce).getFunctionCall();
const witness = await wallet.createAuthWit(account, { caller: bridgeAddr, call: functionCall });
await bridge.methods
  .exit_to_l1_private(tokenAddr, l1Recipient, amount, EthAddress.ZERO, nonce)
  .send({ from: account, authWitnesses: [witness] });
```

A witness never satisfies a public check. A function the caller runs in public, such as `burn_public` under the bridge's `exit_to_l1_public`, is checked against the auth registry: approve it with `SetPublicAuthwitContractInteraction.create()`, whose intent does take `action` (see "L2 to L1 Exit (Burn + Withdraw)").

### `.send()` resolves to `{ receipt }` — no `.wait()`

In the current wallet-sdk, `.send()` already waits for the transaction to be mined by default and resolves to `{ receipt }` (plus offchain output), not to the receipt itself. With `wait: NO_WAIT` it resolves to `{ txHash }` (plus offchain output) once the transaction is sent, without waiting for it to be mined. `wallet.sendTx()` resolves to the same shapes.

```typescript
// WRONG — .wait() doesn't exist on the Promise that .send() returns
const receipt = await contract.methods.foo(...args).send({ from: account }).wait();

// WRONG — the result wraps the receipt: receipt.txHash is undefined here
const receipt = await contract.methods.foo(...args).send({ from: account });

// CORRECT
const { receipt } = await contract.methods.foo(...args).send({ from: account });
console.log(receipt.txHash, receipt.blockNumber);
```

### Import paths: `@aztec-labs/aztec.js/contracts` (plural)

`Contract` and `BatchCall` are exported from `@aztec-labs/aztec.js/contracts` (plural), not `@aztec-labs/aztec.js/contract`:

```typescript
// WRONG
import { Contract } from '@aztec-labs/aztec.js/contract';

// CORRECT
import { Contract } from '@aztec-labs/aztec.js/contracts';
```

### `AztecAddress.toString()` on Aliased objects returns `[object Object]`

`wallet.getAccounts()` returns `Aliased<AztecAddress>[]`. Calling `.toString()` on the `Aliased` wrapper gives `[object Object]`. You must unwrap first:

```typescript
const accounts = await wallet.getAccounts();  // after requestCapabilities()
const addressStr = accounts[0]?.item.toString();  // undefined when no account is shared
```

### Defer wallet discovery to user action, not page load

Don't auto-discover wallets on page load — it shows unexpected UI (discovery modals, emoji verification) before the user intends to connect. Store the login method preference in localStorage, but only start `discoverWallets()` when the user explicitly clicks "Connect L2 Wallet".

### Token contract: `balance_of_public` is in `nonDispatchPublicFunctions`

Public functions like `balance_of_public` are dispatched through a single `public_dispatch` entry point. They appear in `artifact.nonDispatchPublicFunctions`, not in `artifact.functions`. However, `Contract.at()` correctly merges both into `.methods`, so `contract.methods.balance_of_public(owner).simulate({ from: owner })` works.

---

## Troubleshooting

### No wallets discovered
- Ensure the wallet extension is installed and enabled
- Check that the wallet supports the chain ID and version you're using
- Increase the discovery timeout (default 60s)
- Verify `extensions.enabled: true` in WalletManager config

### "Key exchange timeout" during connection
- **Most common cause**: `establishSecureChannel()` called twice on the same provider (race condition between discovery grace timer and user click — see "Race condition" gotcha above)
- Other causes: calling `establishSecureChannel()` too long after discovery (provider state goes stale)
- The ECDH handshake has a hard 2s timeout for extensions (MITM defense). Legitimate extensions respond near-instantly.
- `establishSecureChannel()` is **stateful and non-reentrant** — never call it twice on the same provider. If it fails, start a fresh discovery.
- Never wrap it in retry logic — retrying corrupts the ECDH handshake state

### Emoji verification fails (emojis don't match)
- This indicates a potential MITM attack - DO NOT proceed
- Cancel the connection and try again
- If persistent, check for malicious extensions or compromised page

### Wallet disconnects unexpectedly
- Tab closure, extension update, or network change can cause disconnects
- Always register `onDisconnect` handlers
- Implement reconnection UI that restarts discovery

### "Method not authorized" errors
- The capability manifest didn't include the required capability
- Or the wallet user denied the specific capability
- Re-request capabilities with the missing permission

### Transaction simulation failures / "contract is not registered" errors
- Contract must be registered with the wallet's PXE first — call `wallet.registerContract(instance, artifact)`
- Get the `ContractInstanceWithAddress` from the aztec node: `await aztecNode.getContract(address)`
- Wrong account address - ensure `from` matches a granted account
- Contract function arguments are incorrect

### `proc_exit` / Barretenberg WASM crash in browser
- Missing COOP/COEP headers — add `Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: credentialless`
- See the COOP/COEP gotcha above for details

---

## Important Types Quick Reference

```typescript
// From @aztec-labs/wallet-sdk/manager
WalletManager           // Main entry point for dApps
WalletProvider          // A discovered wallet
PendingConnection       // Connection awaiting emoji verification
DiscoverySession        // Cancellable discovery session
WalletManagerConfig     // Manager configuration

// From @aztec-labs/wallet-sdk/crypto
hashToEmoji(hash: string, count?: number): string

// From @aztec-labs/wallet-sdk/extension/handlers
BackgroundConnectionHandler   // Wallet background script handler
ContentScriptConnectionHandler // Wallet content script relay
PendingDiscovery             // Pending connection request (wallet side)
ActiveSession                // Established encrypted session (wallet side)

// From @aztec-labs/wallet-sdk/base-wallet
BaseWallet              // Abstract base class for wallet implementations

// From @aztec-labs/aztec.js/wallet
Wallet                  // Connected wallet instance
AppCapabilities         // Permission request manifest
WalletCapabilities      // Permission response
Capability              // Union of all capability types
GrantedCapability       // Union of all granted capability types
GrantedAccountsCapability // Granted accounts with addresses
Aliased<T>             // { alias: string, item: T }

// From @aztec-labs/aztec.js/account
ChainInfo               // { chainId: Fr, version: Fr }
```
