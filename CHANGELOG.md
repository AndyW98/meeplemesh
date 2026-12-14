# Changelog

## [1.7.0](https://github.com/AndyW98/meeplemesh/compare/v1.6.0...v1.7.0) (2026-12-14)

### Features

* table talk, seat memory, takeover and Connector hardening (iteration 5) ([#117](https://github.com/AndyW98/meeplemesh/issues/117)) ([efe34a4](https://github.com/AndyW98/meeplemesh/commit/efe34a42b669cb10f62c542bad60666aca54bab0)), closes [#109](https://github.com/AndyW98/meeplemesh/issues/109) [#110](https://github.com/AndyW98/meeplemesh/issues/110) [#106](https://github.com/AndyW98/meeplemesh/issues/106) [#106](https://github.com/AndyW98/meeplemesh/issues/106) [#107](https://github.com/AndyW98/meeplemesh/issues/107) [#106](https://github.com/AndyW98/meeplemesh/issues/106) [#108](https://github.com/AndyW98/meeplemesh/issues/108)

## [1.6.0](https://github.com/AndyW98/meeplemesh/compare/v1.5.0...v1.6.0) (2026-12-08)

### Features

* Root playtest fixes for generic mode (iteration 4.1) ([#100](https://github.com/AndyW98/meeplemesh/issues/100)) ([da3c769](https://github.com/AndyW98/meeplemesh/commit/da3c769548f7a92cb35eb892343539fdb54ec4e6)), closes [#94](https://github.com/AndyW98/meeplemesh/issues/94) [#91](https://github.com/AndyW98/meeplemesh/issues/91) [#91](https://github.com/AndyW98/meeplemesh/issues/91)

## [1.5.0](https://github.com/AndyW98/meeplemesh/compare/v1.4.0...v1.5.0) (2026-12-07)

### Features

* game-agnostic AI seats for existing TTS mods (iteration 4) ([#84](https://github.com/AndyW98/meeplemesh/issues/84)) ([3225d89](https://github.com/AndyW98/meeplemesh/commit/3225d890312382c43cb49ebf5696a71759806618)), closes [#68](https://github.com/AndyW98/meeplemesh/issues/68) [#64](https://github.com/AndyW98/meeplemesh/issues/64) [#62](https://github.com/AndyW98/meeplemesh/issues/62) [#65](https://github.com/AndyW98/meeplemesh/issues/65) [#66](https://github.com/AndyW98/meeplemesh/issues/66) [#67](https://github.com/AndyW98/meeplemesh/issues/67) [#69](https://github.com/AndyW98/meeplemesh/issues/69) [#70](https://github.com/AndyW98/meeplemesh/issues/70) [#65](https://github.com/AndyW98/meeplemesh/issues/65)

## [1.4.0](https://github.com/AndyW98/meeplemesh/compare/v1.3.0...v1.4.0) (2026-12-07)

### Features

* **ui:** pick the model from a searchable list in the setup guide ([8d21bef](https://github.com/AndyW98/meeplemesh/commit/8d21bef904074ade3d60a5d741c6b77cbb556874))

### Bug fixes

* **agents:** say the model is rate limited after repeated HTTP 429 ([e0a9de7](https://github.com/AndyW98/meeplemesh/commit/e0a9de78efa4b0f4c3aba95a558a10b453c48490))
* **connector:** pass on up to 2000 models instead of 300 ([d4da04f](https://github.com/AndyW98/meeplemesh/commit/d4da04ff4a4771881988c5e6927b0800c76781ac))

## [1.3.0](https://github.com/AndyW98/meeplemesh/compare/v1.2.0...v1.3.0) (2026-12-07)

### Features

* **ui:** explain TTS's Network access prompt while a request waits ([a266ec0](https://github.com/AndyW98/meeplemesh/commit/a266ec00327c76fb95c574ff0f61f8555654cee6)), closes [#58](https://github.com/AndyW98/meeplemesh/issues/58) [#57](https://github.com/AndyW98/meeplemesh/issues/57) [#58](https://github.com/AndyW98/meeplemesh/issues/58) [#58](https://github.com/AndyW98/meeplemesh/issues/58)

### Bug fixes

* **connector:** check the OpenRouter key with GET /key ([60642d7](https://github.com/AndyW98/meeplemesh/commit/60642d7bbceae48c1d95d89ac7b14d3c035a62c4))
* **connector:** keep the Origin header on the settings page's own forms ([e8f2727](https://github.com/AndyW98/meeplemesh/commit/e8f2727ff8887913a08e30240f5cc474404aa91b))
* **sdk:** accept userdata TTS API values ([f207330](https://github.com/AndyW98/meeplemesh/commit/f207330a73984188f804ac16d55f406c27718669))
* **tictactoe:** name the next AI action in the game status ([7bbe481](https://github.com/AndyW98/meeplemesh/commit/7bbe481135f8629da3902df3eaaa58cd0f292360)), closes [#57](https://github.com/AndyW98/meeplemesh/issues/57) [#57](https://github.com/AndyW98/meeplemesh/issues/57)
* **tools:** replace TTS's stock new-table Global script without --allow-replace ([43c9193](https://github.com/AndyW98/meeplemesh/commit/43c919373c6f9ad6ea9350b57deac00a96040c97))
* **ui:** give the setup guide the polished panel look ([3b71209](https://github.com/AndyW98/meeplemesh/commit/3b71209f9a4c111a9083d4c6af781dc998a1f833))
* **ui:** keep panel rows at their set height ([ae2cba9](https://github.com/AndyW98/meeplemesh/commit/ae2cba902025ea13d24a242583de8d1eacd002ef))
* **ui:** label host-panel buttons with the text attribute ([385f1f2](https://github.com/AndyW98/meeplemesh/commit/385f1f2527bd187a8b9caec901783ddfd07b095f)), closes [#56](https://github.com/AndyW98/meeplemesh/issues/56) [#56](https://github.com/AndyW98/meeplemesh/issues/56)
* **ui:** point the network hint at TTS's shield icon ([2b0ad87](https://github.com/AndyW98/meeplemesh/commit/2b0ad874e4a6f6897b5718f005ad9e22ed481758)), closes [#58](https://github.com/AndyW98/meeplemesh/issues/58)
* **ui:** polish the host panel layout and look ([ccba5f8](https://github.com/AndyW98/meeplemesh/commit/ccba5f8e7e7106aaed31da265472af63a75717cd))
* **ui:** size the seat list for four rows ([2d4614e](https://github.com/AndyW98/meeplemesh/commit/2d4614e7db19c3660b4fb5cb3794ed01974676b4))
* **updates:** accept userdata WebRequest values in the update checker ([b3610a5](https://github.com/AndyW98/meeplemesh/commit/b3610a5b713384eb6502f69378a10bbdbc10e1d5))

## [1.2.0](https://github.com/AndyW98/meeplemesh/compare/v1.1.0...v1.2.0) (2026-12-06)

### Features

* iteration 3 - tic-tac-toe adapter, failure handling, in-game test plan ([#54](https://github.com/AndyW98/meeplemesh/issues/54)) ([c4812f7](https://github.com/AndyW98/meeplemesh/commit/c4812f71a8d1b437a13fba791feb15c88c04e025)), closes [#50](https://github.com/AndyW98/meeplemesh/issues/50) [#10](https://github.com/AndyW98/meeplemesh/issues/10)

## [1.1.0](https://github.com/AndyW98/meeplemesh/compare/v1.0.0...v1.1.0) (2026-12-06)

### Features

* iteration 2 - canonical state, board reconciliation, safe saves, rulebook adjudication ([#49](https://github.com/AndyW98/meeplemesh/issues/49)) ([64d6289](https://github.com/AndyW98/meeplemesh/commit/64d628940ab0728bbbde48f03f1598f194070e88)), closes [#6](https://github.com/AndyW98/meeplemesh/issues/6) [#5](https://github.com/AndyW98/meeplemesh/issues/5) [#8](https://github.com/AndyW98/meeplemesh/issues/8) [#7](https://github.com/AndyW98/meeplemesh/issues/7) [#8](https://github.com/AndyW98/meeplemesh/issues/8) [#9](https://github.com/AndyW98/meeplemesh/issues/9) [#7](https://github.com/AndyW98/meeplemesh/issues/7) [#9](https://github.com/AndyW98/meeplemesh/issues/9) [#8](https://github.com/AndyW98/meeplemesh/issues/8) [#46](https://github.com/AndyW98/meeplemesh/issues/46) [#47](https://github.com/AndyW98/meeplemesh/issues/47)

## 1.0.0 (2026-12-06)

### Features

* iteration 1 - SDK foundation, provider, UI, agent queue, releases, Connector ([543c8ea](https://github.com/AndyW98/meeplemesh/commit/543c8ea9fe0a946e00b51f4046933efed46e7845)), closes [#1](https://github.com/AndyW98/meeplemesh/issues/1) [#36](https://github.com/AndyW98/meeplemesh/issues/36) [#2](https://github.com/AndyW98/meeplemesh/issues/2) [#38](https://github.com/AndyW98/meeplemesh/issues/38) [#3](https://github.com/AndyW98/meeplemesh/issues/3) [#40](https://github.com/AndyW98/meeplemesh/issues/40) [#4](https://github.com/AndyW98/meeplemesh/issues/4) [#41](https://github.com/AndyW98/meeplemesh/issues/41) [#32](https://github.com/AndyW98/meeplemesh/issues/32) [#39](https://github.com/AndyW98/meeplemesh/issues/39) [#5](https://github.com/AndyW98/meeplemesh/issues/5) [#43](https://github.com/AndyW98/meeplemesh/issues/43) [#34](https://github.com/AndyW98/meeplemesh/issues/34) [#42](https://github.com/AndyW98/meeplemesh/issues/42) [#33](https://github.com/AndyW98/meeplemesh/issues/33) [#44](https://github.com/AndyW98/meeplemesh/issues/44) [#37](https://github.com/AndyW98/meeplemesh/issues/37)
