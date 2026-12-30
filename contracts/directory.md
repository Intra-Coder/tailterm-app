# Machine discovery

[MachineDirectoryTest.kt](../core/src/test/kotlin/tech/intrador/tailterm/MachineDirectoryTest.kt)
and [DirectoryTests.swift](../ios/Packages/TailtermKit/Tests/DirectoryTests/DirectoryTests.swift)
exercise discovery through the public directory. The [sanitised status](../core/src/test/resources/tailscale-status.json)
is shared by reference. In Swift each call supplies the current Seed order and the directory retains
the last valid answer in memory.

| Kotlin test | Input and observable result | Swift test or exclusion |
| --- | --- | --- |
| `savingAndClearingOptionsChangesTheNextDiscoveryOnLinuxAndMac` | Saved Login user and tmux overrides | Deferred until Machine options exist. |
| `aMachineIsResolvedAgainWithItsCurrentOptionsAndPublishedKeys` | Previously opened Machine with new options and keys | Deferred until options and host key handling exist. |
| `listsLinuxAndMacPeersWithSshPlusTheAnsweringSeed` | Shared status yields exactly 12 Machines | `testDiscoveryThroughSeeds` |
| `excludesWindowsPhonesTabletsAndFunnelNodes` | Shared status excludes every other name and OS | `testDiscoveryThroughSeeds`, `filtersPeersAndHonorsExpiry` |
| `theAnsweringSeedIsListedFromItsSelfEntryWithoutHostKeys` | Self is online with both addresses and zero keys | `testDiscoveryThroughSeeds` |
| `machinesAreNamedAndAddressedByTheFirstLabelOfTheirMagicDnsName` | DNSName supplies the name even when HostName differs. **iOS differs on purpose:** the address is the whole MagicDNS name, so Machines with one short name in different tailnets stay apart | `testDiscoveryThroughSeeds` |
| `onlineMachinesComeFirstAndExpiredKeyMachinesAreOffline` | Shared status gives two groups in name order | `testDiscoveryThroughSeeds` |
| `aMachineWithAnExpiredKeyIsOfflineEvenWhenReportedOnline` | Both flags true means offline | `filtersPeersAndHonorsExpiry` |
| `loginUserIsMacuserOnMacOsAndAlexOnLinux` | Default Login user for each OS | `testDiscoveryThroughSeeds` |
| `eachPeerMachineCarriesItsHostKeys` | Three keys per listed peer | `testDiscoveryThroughSeeds` counts only. Key algorithms and manual Machine flags await host key handling and manual entry. |
| `machineShowsNameOsTailnetAddressAndOnlineState` | Offline Mac with IPv4 first | `testDiscoveryThroughSeeds` |
| `seedsAreQueriedInSavedOrderAsTheirLoginUser` | Three saved Seeds queried in order as their configured Login user | `fallsBackInDefaultOrder` |
| `fallsBackToTheNextSeedWhenOneFailsOrAnswersGarbage` | Unavailable, invalid text, then valid status from the third Seed | `fallsBackInDefaultOrder` |
| `fallsBackInTheEditedOrder` | Reordered Seeds stop at the second | `editedSeedsAndFailedRefresh` |
| `neverQueriesARemovedSeed` | Next call omits a previous Seed entirely | `editedSeedsAndFailedRefresh` |
| `reportsNoSeedsWithoutQueryingAnyMachine` | Empty order makes no calls | `noSeeds` |
| `aDirectoryWithoutASeedListStartsDiscoveryOnlyAfterSavingNames` | Missing configuration, then a saved order and Login user on the same directory | `noSeeds` and `savingSeedsRefreshesOnlyAddedNamesAndKeepsEmptyPreference` |
| `requiringExplicitLoginKeepsSavedUserAndTmuxChoicesWithoutInventingAccounts` | User-only and tmux-only options stay intact when explicit login is required | Android Login user policy |
| `stopsAtTheFirstSeedThatAnswers` | Two valid answers, one call | `testDiscoveryThroughSeeds` |
| `failsWhenNoSeedAnswers` | Missing answer, missing Self and empty text yield no source | `noUsableAnswer` |
| `aSeedQueryThatThrowsIsSkipped` | Error followed by a valid answer | `skipsQueryErrors` |
| `anUpgradedSeedListKeepsItsAccountsUntilASharedUserIsSaved` | Legacy accounts give way to a shared account after saving it | Shared account policy |
| `addingASeedAppliesTheSharedUserBeforeAnySeedAnswers` | New Seed and shared account apply to cached and manual Machines before discovery answers | Shared account policy |
| `aReconnectResolvesTheLatestAccountForASessionOpenedBeforeTheChange` | A reconnect resolves the saved login even when the previous Machine is absent from the latest list | Shared account policy |
| `emptyingTheOrderPreservesBothSharedAndLegacyLoginDefaults` | An empty Seed order keeps the account that Machines already use and makes no queries | Shared account policy |
| `aMachinesOwnAccountWinsUntilTheOverrideIsCleared` | Per-Machine overrides win and can be cleared to use the shared account | Shared account policy |

[TailscaleStatus.kt](../core/src/main/kotlin/tech/intrador/tailterm/TailscaleStatus.kt)
has no separate Kotlin test class. `requiresSelfObject` rejects missing or malformed Self,
`validEmptyAnswerReplacesCache` accepts an object with no eligible Machines, and
`filtersPeersAndHonorsExpiry` covers mixed arrays and malformed fields.
`cancellationStopsDiscovery` checks cancellation separately from ordinary errors.

[MachineListSourceTest](../core/src/test/kotlin/tech/intrador/tailterm/MachineListSourceTest.kt)
also covers `aSeedAnswerIsPublishedWithItsSeedAndTheMomentItAnswered` (`testDiscoveryThroughSeeds`),
`aListNoSeedEverAnsweredHasNoSource` (`noUsableAnswer`) and the failed refresh in
`aFailedOrVpnOffDiscoveryKeepsTheLastAnswer` (`editedSeedsAndFailedRefresh`, also
`failedDiscoveryReturnsCachedMachines` in [MachineCacheTest](../core/src/test/kotlin/tech/intrador/tailterm/MachineCacheTest.kt)).
VPN detection, disk persistence, restarts and concurrent store writes require adapters outside this slice.
