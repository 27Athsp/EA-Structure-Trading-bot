# EA Structure Trading Bots

A collection of MetaTrader Expert Advisors (EAs) built around market structure, supply/demand, and liquidity sweep concepts. Each EA implements a distinct trading methodology ranging from monthly trend-following to intraday session liquidity grabs.

---

## EAs Overview

| EA | Platform | Strategy | Timeframes | Direction | Risk Model |
|----|----------|----------|------------|-----------|------------|
| `AtharvA C.mq4` | MT4 | Multi-TF Structure | MN1 + H1 + W1 | Long only | Risk % |
| `no supply.mq4` | MT4 | No Supply / No Demand | M1 | Both | Fixed lot |
| `ns_adv.mq4` | MT4 | No Supply / No Demand (Advanced) | M1 | Both | Fixed lot |
| `session liq.mq5` | MT5 | Session Liquidity Sweep + BOS | M1 + M5 + H1 + H4 | Both | Risk % |

---

## EA 1 — AtharvA C.mq4

**Strategy**: Monthly Trend + H1 Entry + W1 Exit (`MonthlyTrend_H1Entry_W1Exit`)  
**Version**: 1.03 | **Platform**: MT4 (MQL4)

### Concept

A multi-timeframe structural EA that only buys when the monthly trend is bullish. Entries are triggered on hourly swing low retests, and positions are held until the weekly timeframe confirms a swing high reversal.

### Logic Flow

```
Monthly (MN1) — Trend Filter
       ↓
H1 — Entry Signal (swing low retest)
       ↓
W1 — Exit Signal (swing high confirmation)
```

**1. Monthly Trend Determination (MN1)**
- Scans up to 100 monthly bars for confirmed swing lows and swing highs
- A confirmed swing low: a bearish candle followed by a bullish candle whose close is above the prior bearish candle's high
- A confirmed swing high: a bullish candle followed by a bearish candle whose close is below the prior bullish candle's low
- Trend is **bullish** if the most recent confirmed swing is a swing low; **bearish** if a swing high
- Trend is evaluated once per H1 bar to reduce computation

**2. Entry Signal (H1)**
- Active only when the monthly trend is bullish
- Scans H1 bars for the same swing low confirmation pattern
- Entry trigger price = the high of the bearish H1 candle that formed the swing low
- Trade fires when live price comes within 2 pips of the trigger high
- Price must also be above the monthly swing low (the hard stop level)
- Executes **4 simultaneous market buy orders** to scale into the position with a 500ms delay between each

**3. Exit Signal (W1)**
- Monitors weekly bars for a confirmed swing high
- When detected, all open buy orders are closed at market immediately
- Signal tracking resets to wait for the next setup

### Key Parameters

| Parameter | Default | Description |
|-----------|---------|-------------|
| `RiskPercent` | 1.0 | % of equity risked per full setup (split across 4 orders) |
| `MagicNumber` | 654321 | EA identifier |
| `TriggerProximityPips` | 2.0 | Max distance from H1 trigger high to fire entry |
| `BarsToCheckMN1` | 100 | Monthly bars scanned for trend |
| `BarsToCheckH1` | 200 | Hourly bars scanned for entry signals |
| `BarsToCheckW1` | 50 | Weekly bars scanned for exit signals |
| `Slippage` | 3 | Max slippage in points |

### Risk Management

- **Stop Loss**: Fixed at the monthly swing low (structural level)
- **Take Profit**: None — positions close only on a W1 swing high signal or SL hit
- **Position Sizing**: Risk-based; total equity risk is divided equally across the 4 orders
- **Re-entry Protection**: Prevents duplicate entries on the same H1 signal bar

---

## EA 2 — no supply.mq4

**Strategy**: No Supply / No Demand (NSND) Imbalance Reversal  
**Version**: 1.00 | **Platform**: MT4 (MQL4)

### Concept

Identifies candles exhibiting characteristics of "No Supply" (sellers absent — bullish reversal expected) or "No Demand" (buyers absent — bearish reversal expected) using volume analysis and pinbar structures. Waits for a break of the signal candle's extreme for confirmation before entering.

### Signal Definitions

| Signal | Candle Type | Volume | Pins | Expectation |
|--------|-------------|--------|------|-------------|
| No Demand | Bullish candle | Lower than prior 2 bars | Present | Bearish reversal |
| No Supply | Bearish candle | Lower than prior 2 bars | Present | Bullish reversal |

### Logic Flow

**1. Signal Detection**
- Scans up to 500 historical bars each tick
- Checks every bar for the three conditions: candle direction + low volume + pin wicks
- Registers the bar index as a pending signal

**2. Confirmation**
- Looks forward up to `NSNDcount` bars from the signal bar for a closing break
- **No Supply (BUY)**: Confirmed when a subsequent candle closes above the signal bar's high
- **No Demand (SELL)**: Confirmed when a subsequent candle closes below the signal bar's low
- Executes immediately at market on confirmation

**3. Helper Functions**
- `f_Bull_or_Bear()` — classifies candles as bullish or bearish
- `f_Low_Volume()` — compares volume against prior 2 bars
- `f_Pins()` — detects wick/pin characteristics indicating absorption
- `ManageTrailingStop()` — updates SL on live positions if trailing is enabled

### Key Parameters

| Parameter | Default | Description |
|-----------|---------|-------------|
| `LotSize` | 0.1 | Fixed lot size per trade |
| `StopLoss` | 50 | SL in points (×10 = 500 pts effective) |
| `TakeProfit` | 200 | TP in points (×10 = 2000 pts effective) |
| `NSNDcount` | 10 | Bars to wait for break confirmation |
| `barcount` | 500 | Historical bars to scan |
| `MaxOpenTrades` | 5 | Max simultaneous positions |
| `UseTrailingStop` | false | Enable/disable trailing stop |
| `MagicNumber` | 12345 | EA identifier |

### Risk Management

- Fixed lot size (no risk-based sizing)
- Hard SL and TP at fixed distances from entry
- Optional trailing stop (moves every 100 pips, 100 pip step when enabled)
- Maximum 5 concurrent open positions cap

---

## EA 3 — ns_adv.mq4

**Strategy**: No Supply / No Demand (Advanced)  
**Version**: 1.00 | **Platform**: MT4 (MQL4)

### Concept

An advanced variant of the NSND approach, applying the same core signal logic — low volume pinbar formations as markers of supply/demand imbalance — with a restructured codebase. The strategy and parameters are functionally equivalent to `no supply.mq4`.

### Logic Flow

Identical to `no supply.mq4`:
1. Scans bars for bullish/bearish candles with low volume and pin characteristics
2. **No Demand** (bullish bar + low vol + pin) → wait for close below signal low → SELL
3. **No Supply** (bearish bar + low vol + pin) → wait for close above signal high → BUY
4. Fixed SL/TP applied at entry; optional trailing stop management

### Key Differences from `no supply.mq4`

- Refactored internal structure and function organization
- Same parameter set and execution model
- Intended as a cleaner foundation for further development

### Key Parameters

Same as `no supply.mq4` — refer to the table above.

---

## EA 4 — session liq.mq5

**Strategy**: London/Tokyo Session Liquidity Sweep + M1 Break of Structure  
**Version**: 1.13 | **Platform**: MT5 (MQL5)

### Concept

The most sophisticated EA in the collection. It identifies session highs and lows (London, Tokyo, H1, H4), watches for liquidity sweeps beyond those levels on M5, and then waits for a M1 break of structure (BOS) as the precise entry trigger — a classic "sweep and reverse" smart money methodology.

### Logic Flow

```
Session Builds Range (London / Tokyo / H1 / H4)
       ↓
M5 Candle Sweeps Beyond Frozen Level (+min distance)
       ↓
M1 BOS Confirmation in Opposite Direction (within 30 bars)
       ↓
Trade Entry with Structured Exit (Breakeven → Partial → Full TP)
```

**Phase 1 — Session Range Construction**
- **London Session**: UTC 07:00–11:00 — tracks highest high and lowest low during window
- **Tokyo Session**: UTC 00:00–06:00 — same tracking
- **H1/H4 Reference Levels**: Optionally treats the prior H1 or H4 candle high/low as sweepable levels
- Ranges freeze when the first closed bar appears after session end
- All ranges reset at UTC midnight daily

**Phase 2 — Sweep Detection (M5)**
- Monitors live M5 candles for excursions beyond frozen session levels
- **Low sweep**: Price breaks below session low by at least `InpMinSweepDistancePoints` (default 20 pts)
- **High sweep**: Price breaks above session high by at least the same minimum
- Spread must be below `InpMaxSpreadPoints` (default 80 pts) for the signal to register
- Optional multi-TF bias filter: H1/H4 structure must align with the sweep direction

**Phase 3 — Break of Structure Confirmation (M1)**
- After a sweep registers, the EA scans M1 bars for a BOS of the nearest swing formed post-sweep
- **Bullish BOS** (after low sweep): M1 close above the first confirmed swing high → BUY
- **Bearish BOS** (after high sweep): M1 close below the first confirmed swing low → SELL
- Swing confirmation uses a 3-bar pattern (bar[1] high/low must exceed bar[0] and bar[2])
- If no BOS forms within `InpBosTimeoutBarsM1` (default 30) M1 bars, signal expires

**Phase 4 — Trade Execution**
- **BUY**: Entry at BOS close, SL at sweep low extreme, TP at session high
- **SELL**: Entry at BOS close, SL at sweep high extreme, TP at session low
- Position size calculated dynamically: `Risk % of balance ÷ (SL distance × point value)`
- Only 1 open position allowed per symbol at any time

**Phase 5 — Position Management**
- **Breakeven**: SL moves to entry price once trade reaches `InpBreakEvenRR` × initial risk (default 2R)
- **Partial Profit**: 50% of position closed at `InpPartialTakeProfitRR` × initial risk (default 3R)
- Remaining 50% runs to full TP at the opposite session extreme

### Key Parameters

| Parameter | Default | Description |
|-----------|---------|-------------|
| `InpRiskPercent` | 1.0 | % of balance risked per trade |
| `InpEnableLondonSession` | true | Trade London session sweeps |
| `InpEnableTokyoSession` | true | Trade Tokyo session sweeps |
| `InpEnableH1LevelSweep` | true | Also sweep prior H1 candle highs/lows |
| `InpEnableH4LevelSweep` | true | Also sweep prior H4 candle highs/lows |
| `InpMinSweepDistancePoints` | 20.0 | Minimum excursion beyond level to count as a sweep |
| `InpMaxSpreadPoints` | 80.0 | Spread filter — no entry if spread exceeds this |
| `InpBosTimeoutBarsM1` | 30 | M1 bars to wait for BOS before signal expires |
| `InpEnableBosConfirmation` | true | Require M1 BOS before entry |
| `InpEnableMultiTFBias` | true | Require H1/H4 structure alignment |
| `InpH1BiasLookbackBars` | 120 | H1 bars for bias calculation |
| `InpH4BiasLookbackBars` | 120 | H4 bars for bias calculation |
| `InpEnableBreakEven` | true | Move SL to entry at defined R-multiple |
| `InpBreakEvenRR` | 2.0 | R-multiple trigger for breakeven |
| `InpEnablePartialAtRR` | true | Take partial profit at defined R-multiple |
| `InpPartialTakeProfitRR` | 3.0 | R-multiple trigger for 50% close |
| `InpMagicNumber` | 26032701 | EA identifier |
| `InpSlippagePoints` | 20 | Max slippage in points |

### Risk Management

- Dynamic lot sizing tied to account balance and SL distance
- Hard SL at the sweep extreme (the liquidity level itself)
- TP anchored to the opposite session boundary
- Spread filter prevents entering during high-spread conditions
- Minimum sweep distance prevents false trigger at level edges
- Global variable persistence tracks original risk distance across ticks for accurate R-multiple calculations
- Max 1 position per symbol prevents overexposure

### Notable Technical Features

- Built with the MQL5 `CTrade` library for modern order execution
- Struct-based state machine for clean phase tracking
- Auto-detects broker UTC offset or accepts manual input
- UTC-based session windows — broker timezone agnostic
- Trading hours filter (configurable UTC window, default 00:00–21:00)

---

## Strategy Comparison

| Aspect | AtharvA C | no supply | ns_adv | session liq |
|--------|-----------|-----------|--------|-------------|
| Trend filter | Monthly (MN1) | None | None | H1/H4 bias |
| Entry timeframe | H1 | M1 | M1 | M1 (BOS) |
| Exit timeframe | W1 (structural) | Fixed TP | Fixed TP | Session extreme |
| Entry model | Swing retest | Imbalance break | Imbalance break | Post-sweep BOS |
| # of orders | 4 per signal | 1 | 1 | 1 (with partial) |
| Max concurrent | 1 setup | 5 | 5 | 1 |
| Trailing stop | No | Optional | Optional | No |
| Breakeven | No | No | No | Yes (2R) |
| Partial close | No | No | No | Yes (3R, 50%) |

---

## Requirements

- **AtharvA C / no supply / ns_adv**: MetaTrader 4 (MT4) with MQL4 compiler
- **session liq**: MetaTrader 5 (MT5) with MQL5 compiler
- Volume data required for `no supply` and `ns_adv` EAs (real or tick volume)
- For `session liq`: ensure broker UTC offset is configured correctly or use auto-detect
