---
name: wallet-sdk
description: "Use when working with Aztec wallet integration, @aztec-labs/wallet-sdk, wallet discovery, wallet connection, emoji verification, or capability manifests. Covers dApp frontend integration and wallet extension development."
---

Use the comprehensive reference in [wallet-sdk.md](wallet-sdk.md) for all wallet-sdk integration patterns, API reference, and React examples.

It targets Aztec 6.x, published under `@aztec-labs/*`. 5.x and older publish under `@aztec/*`, and the two scopes never mix.

It is over 70 KB. Read its Contents list, then the sections of every row below that matches your question. Before you write or change code with its help, also read all of "Gotchas & Lessons Learned": some gotchas correct examples elsewhere in the file. Where a code example disagrees with a stated rule (a gotcha, a WRONG and CORRECT pair, a **Critical** note), follow the rule. To find a section, run `grep -n '^##' wallet-sdk.md` in this skill's directory and read from the line it gives.

| Question | Sections of wallet-sdk.md |
|---|---|
| Any change to the connection: discovery, the secure channel, emoji verification, capabilities, account selection or disconnects | **Always** "The Connection Lifecycle is Six Distinct Phases", "Guard Against Concurrent Flow Operations" and the connection gotchas: "Understanding the two timeouts: discovery vs ECDH handshake", "Discovery timing: use `onWalletDiscovered` with a grace-then-connect pattern", "Race condition: discovery grace timer vs user interaction" and "`requestCapabilities` MUST be the primary flow for external wallets"; the connection errors in "Error Handling Best Practices"; and the "Troubleshooting" entries on discovery, the key exchange, emoji verification and disconnects (emojis that do not match mean a potential MITM attack: do not proceed). Then the PART 1 steps the change touches ("Step 1: Configure WalletManager and Discover Wallets" to "Step 3: Request Capabilities (Account Selection)", and "Step 7: Handle Disconnection"), "Emoji Verification System", "Separate Channel Verification from Account Selection", "Disconnect Handler Grace Period (HMR/Fast Refresh)", "Wallet Adapter Cache Invalidation via Query Key", "Use Selected Account in Adapter, Not `getAccounts()[0]`", "Account Switching UX: Inline in Dropdown, Not a Modal", "ChainInfo: correct values AND correct types", "Account objects are `{ alias, item }` wrappers", "`WalletProvider.icon` may be undefined", the "Connect External" gotcha, "Defer wallet discovery to user action, not page load" and "Always Offer Embedded Wallet Fallback" |
| Capability manifests and permissions | "Capability Manifest Reference", "Step 3: Request Capabilities (Account Selection)", "Simulation Capabilities: utility vs transaction Scope" and "Don't send empty `contracts` array in capabilities" |
| Transactions, simulations and contract calls | "Step 4: Register Contracts" to "Step 6: Simulate (View) Calls", "Wallet Interface Methods (Complete Reference)", "Simulation Capabilities: utility vs transaction Scope" and the gotchas from "COOP/COEP headers required for `Contract.at()` and `.simulate()`" to "Token contract: `balance_of_public` is in `nonDispatchPublicFunctions`" |
| L1-L2 bridges | "Common Bridge Patterns (L1-L2)", with the transactions row: its examples send transactions and create authwits |
| A React dApp | "Complete React Integration Example", "Key Patterns from Reference Implementation" and "Architecture & UX Patterns (from production dApps)", with the connection row |
| A wallet extension | "PART 2: Wallet Extension Development" and "Emoji Verification System" |
| Imports, types and orientation | "Overview", "Architecture at a Glance", "Package Exports" and "Important Types Quick Reference" |
| Errors and debugging | "Error Handling Best Practices" and "Troubleshooting" |

Key principles:
- Always use `WalletManager.configure()` + `getAvailableWallets()` for wallet discovery (not legacy injected globals)
- Always implement emoji verification via `hashToEmoji()` after `establishSecureChannel()`
- Always use `requestCapabilities(manifest)` to declare permissions upfront
- Always handle `provider.onDisconnect()` for unexpected disconnections
- Prefer `Contract.at(address, artifact, wallet)` + `.methods.fn().send()` over raw `wallet.sendTx()`
- Use `BatchCall` for multiple view/simulation calls
- Register contracts before interacting: `wallet.registerContract(instance, artifact)`
- Never call `establishSecureChannel()` twice on the same provider, and never retry it: a second call corrupts the ECDH handshake. If it fails, the user must start a fresh discovery.
