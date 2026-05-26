//+------------------------------------------------------------------+
//|                                         LondonSweepLiquidityEA.mq5|
//|      London/Tokyo session sweep EA with M5 sweep + M1 BOS entry  |
//+------------------------------------------------------------------+
#property strict
#property version   "1.13"
#property description "Trades London, Tokyo, and closed H1/H4 candle sweeps using live M5 breaks and M1 BOS confirmation."

#include <Trade/Trade.mqh>

input bool     InpEnableLondonSession       = true;     // Enable London session range
input int      InpLondonStartHourUTC        = 7;        // London range start hour (UTC) = 12:30 IST
input int      InpLondonStartMinuteUTC      = 0;        // London range start minute (UTC)
input int      InpLondonEndHourUTC          = 11;       // London range end hour (UTC) = 16:30 IST
input int      InpLondonEndMinuteUTC        = 0;        // London range end minute (UTC)

input bool     InpEnableTokyoSession        = true;     // Enable Tokyo session range
input int      InpTokyoStartHourUTC         = 0;        // Tokyo range start hour (UTC)
input int      InpTokyoStartMinuteUTC       = 0;        // Tokyo range start minute (UTC)
input int      InpTokyoEndHourUTC           = 6;        // Tokyo range end hour (UTC)
input int      InpTokyoEndMinuteUTC         = 0;        // Tokyo range end minute (UTC)

input bool     InpEnableH1LevelSweep        = true;     // Enable sweeps of the most recently closed H1 candle high/low
input bool     InpEnableH4LevelSweep        = true;     // Enable sweeps of the most recently closed H4 candle high/low

input bool     InpUseTradingHoursFilter     = true;     // Restrict sweep/entry checks to a UTC window
input int      InpTradeWindowStartHourUTC   = 0;        // Trading window start hour (UTC)
input int      InpTradeWindowStartMinuteUTC = 0;        // Trading window start minute (UTC)
input int      InpTradeWindowEndHourUTC     = 21;       // Trading window end hour (UTC)
input int      InpTradeWindowEndMinuteUTC   = 0;        // Trading window end minute (UTC)

input double   InpRiskPercent               = 1.0;      // Risk per trade (% of balance)
input int      InpBosTimeoutBarsM1          = 30;       // Max M1 candles allowed after the sweep for BOS confirmation
input double   InpMaxSpreadPoints           = 80.0;     // Max spread in points (0 disables)
input double   InpMinSweepDistancePoints    = 20.0;     // Min sweep distance beyond level in points (0 disables)
input bool     InpEnableBosConfirmation     = true;     // Enable M1 BOS confirmation
input bool     InpEnableMultiTFBias         = true;     // Filter trades using aligned H1 and H4 structure
input int      InpH1BiasLookbackBars        = 120;      // H1 bars scanned to detect structure bias
input int      InpH4BiasLookbackBars        = 120;      // H4 bars scanned to detect structure bias
input bool     InpEnableBreakEven           = true;     // Move stop to breakeven after target RR
input double   InpBreakEvenRR               = 2.0;      // Reward-to-risk threshold for breakeven
input bool     InpEnablePartialAtRR         = true;     // Close half position at target RR
input double   InpPartialTakeProfitRR       = 3.0;      // Reward-to-risk threshold for partial booking
input double   InpHoldFullVolumeIfLotsLE    = 0.01;     // Keep full position if lot size is this value or lower

input bool     InpUseAutoBrokerUtcOffset    = true;     // Auto-detect broker server UTC offset
input int      InpManualBrokerUtcOffsetHrs  = 0;        // Manual server UTC offset in hours

input ulong    InpMagicNumber               = 26032701; // Magic number
input int      InpSlippagePoints            = 20;       // Slippage/deviation in points

enum LevelType
{
   LEVEL_LOW = 0,
   LEVEL_HIGH = 1
};

enum BiasDirection
{
   BIAS_NEUTRAL = 0,
   BIAS_BULLISH = 1,
   BIAS_BEARISH = -1
};

struct Candle
{
   datetime time;
   double   open;
   double   high;
   double   low;
   double   close;
};

struct SweepState
{
   bool     pending;
   bool     consumed;
   bool     traded;
   datetime sweep_bar_time;
   datetime sweep_source_bar_time;
   double   sweep_extreme;
   int      bars_waited;
   datetime last_m1_bar_time;
   bool     bos_reference_found;
   double   bos_reference_price;
   datetime bos_reference_time;
};

struct SessionState
{
   string     name;
   bool       enabled;
   int        start_minutes;
   int        end_minutes;
   double     high;
   double     low;
   bool       levels_ready;
   bool       levels_frozen;
   SweepState low_sweep;
   SweepState high_sweep;
};

CTrade      g_trade;
SessionState g_london_session;
SessionState g_tokyo_session;
SessionState g_h1_reference;
SessionState g_h4_reference;
int          g_current_utc_day_key = -1;
datetime     g_last_m1_bar_open    = 0;
datetime     g_last_m5_bar_open    = 0;
datetime     g_last_h1_bar_open    = 0;
datetime     g_last_h4_bar_open    = 0;

//+------------------------------------------------------------------+
//| Utility helpers                                                  |
//+------------------------------------------------------------------+
int MinutesFromInputs(const int hour_value,const int minute_value)
{
   return(hour_value * 60 + minute_value);
}

int GetBrokerUtcOffsetSeconds()
{
   if(!InpUseAutoBrokerUtcOffset)
      return(InpManualBrokerUtcOffsetHrs * 3600);

   return((int)(TimeCurrent() - TimeGMT()));
}

datetime ServerToUtc(const datetime server_time)
{
   return(server_time - GetBrokerUtcOffsetSeconds());
}

int GetUtcDayKey(const datetime utc_time)
{
   MqlDateTime parts;
   TimeToStruct(utc_time, parts);
   return(parts.year * 10000 + parts.mon * 100 + parts.day);
}

int GetUtcMinutesOfDay(const datetime utc_time)
{
   MqlDateTime parts;
   TimeToStruct(utc_time, parts);
   return(parts.hour * 60 + parts.min);
}

bool IsMinutesInWindow(const int minutes,const int start_minutes,const int end_minutes)
{
   if(start_minutes == end_minutes)
      return(true);

   if(start_minutes < end_minutes)
      return(minutes >= start_minutes && minutes < end_minutes);

   return(minutes >= start_minutes || minutes < end_minutes);
}

double NormalizePrice(const double price)
{
   return(NormalizeDouble(price, _Digits));
}

int VolumeDigits()
{
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(step <= 0.0)
      return(2);

   int digits = 0;
   double scaled_step = step;
   while(digits < 8 && MathAbs(MathRound(scaled_step) - scaled_step) > 1e-8)
   {
      scaled_step *= 10.0;
      digits++;
   }

   return(digits);
}

double NormalizeVolume(const double raw_volume)
{
   double min_volume = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double max_volume = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double step       = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   if(step <= 0.0 || raw_volume <= 0.0 || raw_volume < min_volume)
      return(0.0);

   double volume = MathFloor((raw_volume / step) + 1e-8) * step;
   volume = MathMin(volume, max_volume);
   return(NormalizeDouble(volume, VolumeDigits()));
}

double CurrentSpreadPoints()
{
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0.0 || bid <= 0.0)
      return(0.0);

   return((ask - bid) / _Point);
}

bool HasOpenPosition()
{
   if(!PositionSelect(_Symbol))
      return(false);

   return(PositionGetInteger(POSITION_MAGIC) == (long)InpMagicNumber);
}

bool LoadCandleFromTimeframe(const ENUM_TIMEFRAMES timeframe,const int shift,Candle &candle)
{
   candle.time  = iTime(_Symbol, timeframe, shift);
   candle.open  = iOpen(_Symbol, timeframe, shift);
   candle.high  = iHigh(_Symbol, timeframe, shift);
   candle.low   = iLow(_Symbol, timeframe, shift);
   candle.close = iClose(_Symbol, timeframe, shift);
   return(candle.time > 0);
}

bool LoadM1Candle(const int shift,Candle &candle)
{
   return(LoadCandleFromTimeframe(PERIOD_M1, shift, candle));
}

string BuildRiskKey(const ulong ticket)
{
   return(StringFormat("LSLQ_RISK_%s_%I64u", _Symbol, ticket));
}

string BuildPartialKey(const ulong ticket)
{
   return(StringFormat("LSLQ_PARTIAL_%s_%I64u", _Symbol, ticket));
}

void StoreOriginalRiskDistance(const ulong ticket,const double risk_distance)
{
   if(ticket == 0 || risk_distance <= 0.0)
      return;

   GlobalVariableSet(BuildRiskKey(ticket), risk_distance);
}

double GetOriginalRiskDistance(const ulong ticket)
{
   string key = BuildRiskKey(ticket);
   if(GlobalVariableCheck(key))
      return(GlobalVariableGet(key));

   return(0.0);
}

bool WasPartialTaken(const ulong ticket)
{
   string key = BuildPartialKey(ticket);
   return(GlobalVariableCheck(key) && GlobalVariableGet(key) > 0.5);
}

void MarkPartialTaken(const ulong ticket)
{
   if(ticket == 0)
      return;

   GlobalVariableSet(BuildPartialKey(ticket), 1.0);
}

//+------------------------------------------------------------------+
//| Session state helpers                                            |
//+------------------------------------------------------------------+
void ResetSweepState(SweepState &state)
{
   state.pending             = false;
   state.consumed            = false;
   state.traded              = false;
   state.sweep_bar_time      = 0;
   state.sweep_source_bar_time = 0;
   state.sweep_extreme       = 0.0;
   state.bars_waited         = 0;
   state.last_m1_bar_time    = 0;
   state.bos_reference_found = false;
   state.bos_reference_price = 0.0;
   state.bos_reference_time  = 0;
}

void ConfigureSession(SessionState &session,const string name,const bool enabled,const int start_minutes,const int end_minutes)
{
   session.name          = name;
   session.enabled       = enabled;
   session.start_minutes = start_minutes;
   session.end_minutes   = end_minutes;
}

void ResetSessionForDay(SessionState &session)
{
   session.high          = 0.0;
   session.low           = 0.0;
   session.levels_ready  = false;
   session.levels_frozen = false;
   ResetSweepState(session.low_sweep);
   ResetSweepState(session.high_sweep);
}

void ConfigureSessions()
{
   ConfigureSession(g_london_session,
                    "London",
                    InpEnableLondonSession,
                    MinutesFromInputs(InpLondonStartHourUTC, InpLondonStartMinuteUTC),
                    MinutesFromInputs(InpLondonEndHourUTC, InpLondonEndMinuteUTC));

   ConfigureSession(g_tokyo_session,
                    "Tokyo",
                    InpEnableTokyoSession,
                    MinutesFromInputs(InpTokyoStartHourUTC, InpTokyoStartMinuteUTC),
                    MinutesFromInputs(InpTokyoEndHourUTC, InpTokyoEndMinuteUTC));

   ConfigureSession(g_h1_reference,
                    "H1",
                    InpEnableH1LevelSweep,
                    0,
                    0);

   ConfigureSession(g_h4_reference,
                    "H4",
                    InpEnableH4LevelSweep,
                    0,
                    0);
}

void ResetDailyState(const int new_day_key)
{
   g_current_utc_day_key = new_day_key;
   ResetSessionForDay(g_london_session);
   ResetSessionForDay(g_tokyo_session);
   ResetSessionForDay(g_h1_reference);
   ResetSessionForDay(g_h4_reference);
}

void UpdateSessionLevels(SessionState &session,const Candle &bar,const int utc_minutes)
{
   if(!session.enabled)
      return;

   bool in_session = IsMinutesInWindow(utc_minutes, session.start_minutes, session.end_minutes);
   if(in_session)
   {
      if(!session.levels_ready)
      {
         session.high         = bar.high;
         session.low          = bar.low;
         session.levels_ready = true;
      }
      else
      {
         session.high = MathMax(session.high, bar.high);
         session.low  = MathMin(session.low, bar.low);
      }
   }

   // The first closed bar that arrives after the session window freezes the range.
   if(session.levels_ready && !session.levels_frozen && !in_session)
      session.levels_frozen = true;
}

void SeedSessionsFromHistory()
{
   datetime now_utc = ServerToUtc(TimeCurrent());
   int today_key    = GetUtcDayKey(now_utc);
   ResetDailyState(today_key);

   MqlRates rates[];
   ArraySetAsSeries(rates, false);
   int copied = CopyRates(_Symbol, PERIOD_M1, 0, 3000, rates);
   if(copied <= 0)
      return;

   for(int i = 0; i < copied; i++)
   {
      datetime bar_utc = ServerToUtc(rates[i].time);
      if(GetUtcDayKey(bar_utc) != today_key)
         continue;

      Candle bar;
      bar.time  = rates[i].time;
      bar.open  = rates[i].open;
      bar.high  = rates[i].high;
      bar.low   = rates[i].low;
      bar.close = rates[i].close;

      int utc_minutes = GetUtcMinutesOfDay(bar_utc);
      UpdateSessionLevels(g_tokyo_session, bar, utc_minutes);
      UpdateSessionLevels(g_london_session, bar, utc_minutes);
   }
}

void SeedReferenceLevelsFromTimeframe(SessionState &reference_state,const ENUM_TIMEFRAMES timeframe)
{
   if(!reference_state.enabled)
      return;

   Candle closed_bar;
   if(!LoadCandleFromTimeframe(timeframe, 1, closed_bar))
      return;

   reference_state.high          = closed_bar.high;
   reference_state.low           = closed_bar.low;
   reference_state.levels_ready  = true;
   reference_state.levels_frozen = true;
}

void SeedReferenceLevels()
{
   SeedReferenceLevelsFromTimeframe(g_h1_reference, PERIOD_H1);
   SeedReferenceLevelsFromTimeframe(g_h4_reference, PERIOD_H4);
}

void RefreshReferenceLevelsOnNewBar(SessionState &reference_state,const ENUM_TIMEFRAMES timeframe,datetime &last_bar_open)
{
   datetime current_bar_open = iTime(_Symbol, timeframe, 0);
   if(current_bar_open <= 0)
      return;

   if(last_bar_open == 0)
   {
      last_bar_open = current_bar_open;
      SeedReferenceLevelsFromTimeframe(reference_state, timeframe);
      return;
   }

   if(current_bar_open == last_bar_open)
      return;

   last_bar_open = current_bar_open;
   SeedReferenceLevelsFromTimeframe(reference_state, timeframe);
   ResetSweepState(reference_state.low_sweep);
   ResetSweepState(reference_state.high_sweep);
}

void EnsureDayState(const int day_key)
{
   if(day_key == g_current_utc_day_key)
      return;

   ResetDailyState(day_key);
   SeedReferenceLevels();
}

bool TradingWindowAllowsSignals(const int utc_minutes)
{
   if(!InpUseTradingHoursFilter)
      return(true);

   int start_minutes = MinutesFromInputs(InpTradeWindowStartHourUTC, InpTradeWindowStartMinuteUTC);
   int end_minutes   = MinutesFromInputs(InpTradeWindowEndHourUTC, InpTradeWindowEndMinuteUTC);
   return(IsMinutesInWindow(utc_minutes, start_minutes, end_minutes));
}

//+------------------------------------------------------------------+
//| BOS confirmation helpers                                         |
//+------------------------------------------------------------------+
bool GetLatestConfirmedSwingHigh(Candle &swing_bar)
{
   Candle left_bar, middle_bar, right_bar;
   if(!LoadM1Candle(3, left_bar) || !LoadM1Candle(2, middle_bar) || !LoadM1Candle(1, right_bar))
      return(false);

   if(middle_bar.high > left_bar.high && middle_bar.high >= right_bar.high)
   {
      swing_bar = middle_bar;
      return(true);
   }

   return(false);
}

bool GetLatestConfirmedSwingLow(Candle &swing_bar)
{
   Candle left_bar, middle_bar, right_bar;
   if(!LoadM1Candle(3, left_bar) || !LoadM1Candle(2, middle_bar) || !LoadM1Candle(1, right_bar))
      return(false);

   if(middle_bar.low < left_bar.low && middle_bar.low <= right_bar.low)
   {
      swing_bar = middle_bar;
      return(true);
   }

   return(false);
}

bool IsConfirmedSwingHigh(const ENUM_TIMEFRAMES timeframe,const int shift,Candle &swing_bar)
{
   Candle older_bar, middle_bar, newer_bar;
   if(shift <= 1)
      return(false);

   if(!LoadCandleFromTimeframe(timeframe, shift + 1, older_bar) ||
      !LoadCandleFromTimeframe(timeframe, shift, middle_bar) ||
      !LoadCandleFromTimeframe(timeframe, shift - 1, newer_bar))
      return(false);

   if(middle_bar.high > older_bar.high && middle_bar.high >= newer_bar.high)
   {
      swing_bar = middle_bar;
      return(true);
   }

   return(false);
}

bool IsConfirmedSwingLow(const ENUM_TIMEFRAMES timeframe,const int shift,Candle &swing_bar)
{
   Candle older_bar, middle_bar, newer_bar;
   if(shift <= 1)
      return(false);

   if(!LoadCandleFromTimeframe(timeframe, shift + 1, older_bar) ||
      !LoadCandleFromTimeframe(timeframe, shift, middle_bar) ||
      !LoadCandleFromTimeframe(timeframe, shift - 1, newer_bar))
      return(false);

   if(middle_bar.low < older_bar.low && middle_bar.low <= newer_bar.low)
   {
      swing_bar = middle_bar;
      return(true);
   }

   return(false);
}

bool FindTwoRecentSwingHighs(const ENUM_TIMEFRAMES timeframe,const int max_lookback,double &latest_high,double &previous_high)
{
   latest_high = 0.0;
   previous_high = 0.0;
   int found = 0;

   for(int shift = 2; shift <= max_lookback; shift++)
   {
      Candle swing_bar;
      if(!IsConfirmedSwingHigh(timeframe, shift, swing_bar))
         continue;

      if(found == 0)
      {
         latest_high = swing_bar.high;
         found++;
      }
      else
      {
         previous_high = swing_bar.high;
         return(true);
      }
   }

   return(false);
}

bool FindTwoRecentSwingLows(const ENUM_TIMEFRAMES timeframe,const int max_lookback,double &latest_low,double &previous_low)
{
   latest_low = 0.0;
   previous_low = 0.0;
   int found = 0;

   for(int shift = 2; shift <= max_lookback; shift++)
   {
      Candle swing_bar;
      if(!IsConfirmedSwingLow(timeframe, shift, swing_bar))
         continue;

      if(found == 0)
      {
         latest_low = swing_bar.low;
         found++;
      }
      else
      {
         previous_low = swing_bar.low;
         return(true);
      }
   }

   return(false);
}

BiasDirection GetStructureBias(const ENUM_TIMEFRAMES timeframe,const int lookback_bars)
{
   double latest_high = 0.0, previous_high = 0.0;
   double latest_low  = 0.0, previous_low  = 0.0;

   bool has_highs = FindTwoRecentSwingHighs(timeframe, lookback_bars, latest_high, previous_high);
   bool has_lows  = FindTwoRecentSwingLows(timeframe, lookback_bars, latest_low, previous_low);

   if(!has_highs || !has_lows)
      return(BIAS_NEUTRAL);

   if(latest_high > previous_high && latest_low > previous_low)
      return(BIAS_BULLISH);

   if(latest_high < previous_high && latest_low < previous_low)
      return(BIAS_BEARISH);

   return(BIAS_NEUTRAL);
}

BiasDirection GetTrendBias()
{
   BiasDirection h1_bias = GetStructureBias(PERIOD_H1, InpH1BiasLookbackBars);
   BiasDirection h4_bias = GetStructureBias(PERIOD_H4, InpH4BiasLookbackBars);

   if(h1_bias == BIAS_BULLISH && h4_bias == BIAS_BULLISH)
      return(BIAS_BULLISH);

   if(h1_bias == BIAS_BEARISH && h4_bias == BIAS_BEARISH)
      return(BIAS_BEARISH);

   return(BIAS_NEUTRAL);
}

bool BiasAllowsTrade(const LevelType level_type)
{
   if(!InpEnableMultiTFBias)
      return(true);

   BiasDirection bias = GetTrendBias();
   if(level_type == LEVEL_LOW)
      return(bias == BIAS_BULLISH);

   return(bias == BIAS_BEARISH);
}

void TrySetBullishBosReference(SweepState &state)
{
   if(state.bos_reference_found)
      return;

   Candle swing_high;
   if(!GetLatestConfirmedSwingHigh(swing_high))
      return;

   if(swing_high.time <= state.sweep_bar_time)
      return;

   state.bos_reference_found = true;
   state.bos_reference_price = swing_high.high;
   state.bos_reference_time  = swing_high.time;
}

void TrySetBearishBosReference(SweepState &state)
{
   if(state.bos_reference_found)
      return;

   Candle swing_low;
   if(!GetLatestConfirmedSwingLow(swing_low))
      return;

   if(swing_low.time <= state.sweep_bar_time)
      return;

   state.bos_reference_found = true;
   state.bos_reference_price = swing_low.low;
   state.bos_reference_time  = swing_low.time;
}

//+------------------------------------------------------------------+
//| Risk and trade handling                                          |
//+------------------------------------------------------------------+
double CalculateRiskBasedVolume(const ENUM_ORDER_TYPE order_type,const double entry_price,const double stop_loss)
{
   double balance     = AccountInfoDouble(ACCOUNT_BALANCE);
   double risk_amount = balance * (InpRiskPercent / 100.0);
   if(risk_amount <= 0.0)
      return(0.0);

   double profit_for_one_lot = 0.0;
   if(!OrderCalcProfit(order_type, _Symbol, 1.0, entry_price, stop_loss, profit_for_one_lot))
      return(0.0);

   double loss_per_lot = MathAbs(profit_for_one_lot);
   if(loss_per_lot <= 0.0)
      return(0.0);

   return(NormalizeVolume(risk_amount / loss_per_lot));
}

bool StopsAreValid(const ENUM_ORDER_TYPE order_type,const double entry_price,const double stop_loss,const double take_profit)
{
   long stops_level_points = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double min_distance     = stops_level_points * _Point;

   if(order_type == ORDER_TYPE_BUY)
   {
      if(stop_loss >= entry_price || take_profit <= entry_price)
         return(false);
      if((entry_price - stop_loss) < min_distance || (take_profit - entry_price) < min_distance)
         return(false);
   }
   else
   {
      if(stop_loss <= entry_price || take_profit >= entry_price)
         return(false);
      if((stop_loss - entry_price) < min_distance || (entry_price - take_profit) < min_distance)
         return(false);
   }

   return(true);
}

bool ExecuteTrade(const SessionState &session,const LevelType level_type,const double stop_loss,const double take_profit)
{
   if(HasOpenPosition())
   {
      Print("Existing EA position detected on ", _Symbol, ". Skipping new entry.");
      return(false);
   }

   if(!BiasAllowsTrade(level_type))
   {
      Print("H1/H4 trend bias blocked ", session.name, " ", (level_type == LEVEL_LOW ? "BUY" : "SELL"),
            " on ", _Symbol, ".");
      return(false);
   }

   if(InpMaxSpreadPoints > 0.0 && CurrentSpreadPoints() > InpMaxSpreadPoints)
   {
      Print("Spread filter blocked entry. Spread: ", DoubleToString(CurrentSpreadPoints(), 1), " points.");
      return(false);
   }

   ENUM_ORDER_TYPE order_type = (level_type == LEVEL_LOW ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
   double entry_price         = (order_type == ORDER_TYPE_BUY)
                                ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                : SymbolInfoDouble(_Symbol, SYMBOL_BID);

   if(entry_price <= 0.0)
      return(false);

   double normalized_sl = NormalizePrice(stop_loss);
   double normalized_tp = NormalizePrice(take_profit);
   if(!StopsAreValid(order_type, entry_price, normalized_sl, normalized_tp))
   {
      Print("Invalid stop/target distances for ", session.name, " trade on ", _Symbol, ".");
      return(false);
   }

   double volume = CalculateRiskBasedVolume(order_type, entry_price, normalized_sl);
   if(volume <= 0.0)
   {
      Print("Calculated volume is zero. Entry skipped.");
      return(false);
   }

   string comment = session.name + (level_type == LEVEL_LOW ? "LowSweepBuy" : "HighSweepSell");
   bool result = (order_type == ORDER_TYPE_BUY)
                 ? g_trade.Buy(volume, _Symbol, 0.0, normalized_sl, normalized_tp, comment)
                 : g_trade.Sell(volume, _Symbol, 0.0, normalized_sl, normalized_tp, comment);

   if(!result)
   {
      Print("Trade execution failed. Retcode: ", g_trade.ResultRetcode(), " / ", g_trade.ResultRetcodeDescription());
      return(false);
   }

   Print(comment, " opened. Volume=", DoubleToString(volume, VolumeDigits()),
         " SL=", DoubleToString(normalized_sl, _Digits),
         " TP=", DoubleToString(normalized_tp, _Digits));

   if(PositionSelect(_Symbol) && PositionGetInteger(POSITION_MAGIC) == (long)InpMagicNumber)
   {
      ulong position_ticket = (ulong)PositionGetInteger(POSITION_TICKET);
      double open_price     = PositionGetDouble(POSITION_PRICE_OPEN);
      StoreOriginalRiskDistance(position_ticket, MathAbs(open_price - normalized_sl));
   }

   return(true);
}

void ManagePartialTakeProfit()
{
   if(!InpEnablePartialAtRR || InpPartialTakeProfitRR <= 0.0)
      return;

   if(!PositionSelect(_Symbol))
      return;

   if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagicNumber)
      return;

   ulong position_ticket            = (ulong)PositionGetInteger(POSITION_TICKET);
   ENUM_POSITION_TYPE position_type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
   double current_volume            = PositionGetDouble(POSITION_VOLUME);
   double open_price                = PositionGetDouble(POSITION_PRICE_OPEN);
   double take_profit               = PositionGetDouble(POSITION_TP);
   double original_risk             = GetOriginalRiskDistance(position_ticket);

   if(current_volume <= InpHoldFullVolumeIfLotsLE + 1e-8)
      return;

   if(WasPartialTaken(position_ticket))
      return;

   if(open_price <= 0.0 || original_risk <= 0.0)
      return;

   double trigger_price = 0.0;
   if(position_type == POSITION_TYPE_BUY)
   {
      trigger_price = open_price + (original_risk * InpPartialTakeProfitRR);
      double bid_price = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(bid_price < trigger_price)
         return;
   }
   else if(position_type == POSITION_TYPE_SELL)
   {
      trigger_price = open_price - (original_risk * InpPartialTakeProfitRR);
      double ask_price = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(ask_price > trigger_price)
         return;
   }
   else
   {
      return;
   }

   double close_volume = NormalizeVolume(current_volume / 2.0);
   double min_volume   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   if(close_volume <= 0.0)
      return;

   if((current_volume - close_volume) + 1e-8 < min_volume)
      return;

   if(g_trade.PositionClosePartial(_Symbol, close_volume, InpSlippagePoints))
   {
      MarkPartialTaken(position_ticket);
      Print("Partial profit booked at ", DoubleToString(InpPartialTakeProfitRR, 2),
            "R. Closed volume=", DoubleToString(close_volume, VolumeDigits()),
            " remaining TP=", DoubleToString(take_profit, _Digits));
   }
   else
   {
      Print("Partial close failed. Retcode: ", g_trade.ResultRetcode(),
            " / ", g_trade.ResultRetcodeDescription());
   }
}

void ManageBreakEven()
{
   if(!InpEnableBreakEven || InpBreakEvenRR <= 0.0)
      return;

   if(!PositionSelect(_Symbol))
      return;

   if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagicNumber)
      return;

   ulong position_ticket = (ulong)PositionGetInteger(POSITION_TICKET);
   ENUM_POSITION_TYPE position_type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
   double open_price  = PositionGetDouble(POSITION_PRICE_OPEN);
   double stop_loss   = PositionGetDouble(POSITION_SL);
   double take_profit = PositionGetDouble(POSITION_TP);
   double original_risk = GetOriginalRiskDistance(position_ticket);

   if(open_price <= 0.0 || stop_loss <= 0.0)
      return;

   if(original_risk <= 0.0)
      original_risk = MathAbs(open_price - stop_loss);

   if(position_type == POSITION_TYPE_BUY)
   {
      if(stop_loss >= open_price)
         return;

      double trigger_price = open_price + (original_risk * InpBreakEvenRR);
      double bid_price     = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(bid_price < trigger_price)
         return;

      if(g_trade.PositionModify(_Symbol, NormalizePrice(open_price), take_profit))
         Print("BUY position moved to breakeven after reaching ", DoubleToString(InpBreakEvenRR, 2), "R.");
   }
   else if(position_type == POSITION_TYPE_SELL)
   {
      if(stop_loss <= open_price)
         return;

      double trigger_price = open_price - (original_risk * InpBreakEvenRR);
      double ask_price     = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(ask_price > trigger_price)
         return;

      if(g_trade.PositionModify(_Symbol, NormalizePrice(open_price), take_profit))
         Print("SELL position moved to breakeven after reaching ", DoubleToString(InpBreakEvenRR, 2), "R.");
   }
}

//+------------------------------------------------------------------+
//| Sweep detection                                                  |
//+------------------------------------------------------------------+
bool IsValidHighSweep(const SessionState &session,const SweepState &state,const Candle &bar)
{
   if(!session.enabled || !session.levels_ready || !session.levels_frozen || state.pending || state.consumed)
      return(false);

   // A bearish sweep is valid the instant price trades above the session high.
   // The candle does not need to close back below the level; a wick is enough.
   if(bar.high <= session.high)
      return(false);

   double excursion = (bar.high - session.high) / _Point;
   if(InpMinSweepDistancePoints > 0.0 && excursion < InpMinSweepDistancePoints)
      return(false);

   return(true);
}

bool IsValidLowSweep(const SessionState &session,const SweepState &state,const Candle &bar)
{
   if(!session.enabled || !session.levels_ready || !session.levels_frozen || state.pending || state.consumed)
      return(false);

   // A bullish sweep is valid the instant price trades below the session low.
   // The candle does not need to close back above the level; a wick is enough.
   if(bar.low >= session.low)
      return(false);

   double excursion = (session.low - bar.low) / _Point;
   if(InpMinSweepDistancePoints > 0.0 && excursion < InpMinSweepDistancePoints)
      return(false);

   return(true);
}

void RegisterSweep(SweepState &state,const datetime trigger_m1_bar_time,const Candle &bar,const double sweep_extreme)
{
   state.pending             = true;
   state.consumed            = true; // Only the first sweep per level is eligible each day.
   state.traded              = false;
   state.sweep_bar_time      = trigger_m1_bar_time;
   state.sweep_source_bar_time = bar.time;
   state.sweep_extreme       = sweep_extreme;
   state.bars_waited         = 0;
   state.last_m1_bar_time    = 0;
   state.bos_reference_found = false;
   state.bos_reference_price = 0.0;
   state.bos_reference_time  = 0;
}

void RefreshPendingSweepExtreme(SweepState &state,const LevelType level_type,const Candle &live_m5_bar)
{
   if(!state.pending || live_m5_bar.time != state.sweep_source_bar_time)
      return;

   if(level_type == LEVEL_LOW)
      state.sweep_extreme = MathMin(state.sweep_extreme, live_m5_bar.low);
   else
      state.sweep_extreme = MathMax(state.sweep_extreme, live_m5_bar.high);
}

void ProcessSessionSweepOnLiveM5(SessionState &session,const Candle &bar,const datetime current_m1_bar_time)
{
   RefreshPendingSweepExtreme(session.low_sweep, LEVEL_LOW, bar);
   RefreshPendingSweepExtreme(session.high_sweep, LEVEL_HIGH, bar);

   if(IsValidLowSweep(session, session.low_sweep, bar))
   {
      RegisterSweep(session.low_sweep, current_m1_bar_time, bar, bar.low);
      Print(session.name, " low sweep detected instantly on live M5 break. Awaiting M1 bullish BOS.");
   }

   if(IsValidHighSweep(session, session.high_sweep, bar))
   {
      RegisterSweep(session.high_sweep, current_m1_bar_time, bar, bar.high);
      Print(session.name, " high sweep detected instantly on live M5 break. Awaiting M1 bearish BOS.");
   }
}

//+------------------------------------------------------------------+
//| BOS confirmation management                                      |
//+------------------------------------------------------------------+
void ManageBullishBos(SessionState &session,const Candle &closed_m1_bar)
{
   if(!session.low_sweep.pending || closed_m1_bar.time <= session.low_sweep.sweep_bar_time)
      return;

   if(session.low_sweep.last_m1_bar_time == closed_m1_bar.time)
      return;

   session.low_sweep.last_m1_bar_time = closed_m1_bar.time;
   session.low_sweep.bars_waited++;
   if(session.low_sweep.bars_waited > InpBosTimeoutBarsM1)
   {
      session.low_sweep.pending = false;
      Print(session.name, " low sweep expired without M1 bullish BOS confirmation.");
      return;
   }

   if(!InpEnableBosConfirmation)
      return;

   TrySetBullishBosReference(session.low_sweep);
   if(!session.low_sweep.bos_reference_found)
      return;

   // Entry trigger: price closes above the first confirmed swing high formed after the sweep.
   if(closed_m1_bar.time > session.low_sweep.bos_reference_time &&
      closed_m1_bar.close > session.low_sweep.bos_reference_price)
   {
      bool traded = ExecuteTrade(session, LEVEL_LOW, session.low_sweep.sweep_extreme, session.high);
      session.low_sweep.traded  = traded;
      session.low_sweep.pending = false;
   }
}

void ManageBearishBos(SessionState &session,const Candle &closed_m1_bar)
{
   if(!session.high_sweep.pending || closed_m1_bar.time <= session.high_sweep.sweep_bar_time)
      return;

   if(session.high_sweep.last_m1_bar_time == closed_m1_bar.time)
      return;

   session.high_sweep.last_m1_bar_time = closed_m1_bar.time;
   session.high_sweep.bars_waited++;
   if(session.high_sweep.bars_waited > InpBosTimeoutBarsM1)
   {
      session.high_sweep.pending = false;
      Print(session.name, " high sweep expired without M1 bearish BOS confirmation.");
      return;
   }

   if(!InpEnableBosConfirmation)
      return;

   TrySetBearishBosReference(session.high_sweep);
   if(!session.high_sweep.bos_reference_found)
      return;

   // Entry trigger: price closes below the first confirmed swing low formed after the sweep.
   if(closed_m1_bar.time > session.high_sweep.bos_reference_time &&
      closed_m1_bar.close < session.high_sweep.bos_reference_price)
   {
      bool traded = ExecuteTrade(session, LEVEL_HIGH, session.high_sweep.sweep_extreme, session.low);
      session.high_sweep.traded  = traded;
      session.high_sweep.pending = false;
   }
}

void ProcessSessionConfirmationsOnM1(SessionState &session,const Candle &closed_m1_bar)
{
   if(!session.enabled || !session.levels_ready || !session.levels_frozen)
      return;

   ManageBullishBos(session, closed_m1_bar);
   ManageBearishBos(session, closed_m1_bar);
}

//+------------------------------------------------------------------+
//| Bar processing                                                   |
//+------------------------------------------------------------------+
void ProcessClosedM1Bar()
{
   Candle bar;
   if(!LoadM1Candle(1, bar))
      return;

   datetime bar_utc = ServerToUtc(bar.time);
   int day_key      = GetUtcDayKey(bar_utc);
   int utc_minutes  = GetUtcMinutesOfDay(bar_utc);

   EnsureDayState(day_key);

   // Range construction is always done on M1 for precise highs/lows.
   UpdateSessionLevels(g_tokyo_session, bar, utc_minutes);
   UpdateSessionLevels(g_london_session, bar, utc_minutes);

   // Session-based setups stay inside the configured trading window.
   if(TradingWindowAllowsSignals(utc_minutes))
   {
      ProcessSessionConfirmationsOnM1(g_tokyo_session, bar);
      ProcessSessionConfirmationsOnM1(g_london_session, bar);
   }

   // H1/H4 level sweeps can confirm during any session.
   ProcessSessionConfirmationsOnM1(g_h1_reference, bar);
   ProcessSessionConfirmationsOnM1(g_h4_reference, bar);
}

void ProcessLiveM5Bar()
{
   Candle bar;
   if(!LoadCandleFromTimeframe(PERIOD_M5, 0, bar))
      return;

   datetime now_utc = ServerToUtc(TimeCurrent());
   int day_key      = GetUtcDayKey(now_utc);
   int utc_minutes  = GetUtcMinutesOfDay(now_utc);
   datetime current_m1_bar_time = iTime(_Symbol, PERIOD_M1, 0);

   EnsureDayState(day_key);

   // H1/H4 candle high/low sweeps are active at any time.
   ProcessSessionSweepOnLiveM5(g_h1_reference, bar, current_m1_bar_time);
   ProcessSessionSweepOnLiveM5(g_h4_reference, bar, current_m1_bar_time);

   if(!TradingWindowAllowsSignals(utc_minutes))
      return;

   if(current_m1_bar_time <= 0)
      return;

   ProcessSessionSweepOnLiveM5(g_tokyo_session, bar, current_m1_bar_time);
   ProcessSessionSweepOnLiveM5(g_london_session, bar, current_m1_bar_time);
}

//+------------------------------------------------------------------+
//| Standard EA events                                               |
//+------------------------------------------------------------------+
int OnInit()
{
   g_trade.SetExpertMagicNumber((long)InpMagicNumber);
   g_trade.SetDeviationInPoints(InpSlippagePoints);
   g_trade.SetTypeFillingBySymbol(_Symbol);

   ConfigureSessions();
   SeedSessionsFromHistory();
   SeedReferenceLevels();

   g_last_m1_bar_open = iTime(_Symbol, PERIOD_M1, 0);
   g_last_m5_bar_open = iTime(_Symbol, PERIOD_M5, 0);
   g_last_h1_bar_open = iTime(_Symbol, PERIOD_H1, 0);
   g_last_h4_bar_open = iTime(_Symbol, PERIOD_H4, 0);

   return(INIT_SUCCEEDED);
}

void OnTick()
{
   RefreshReferenceLevelsOnNewBar(g_h1_reference, PERIOD_H1, g_last_h1_bar_open);
   RefreshReferenceLevelsOnNewBar(g_h4_reference, PERIOD_H4, g_last_h4_bar_open);

   ManagePartialTakeProfit();
   ManageBreakEven();
   ProcessLiveM5Bar();

   datetime current_m1_bar_open = iTime(_Symbol, PERIOD_M1, 0);
   datetime current_m5_bar_open = iTime(_Symbol, PERIOD_M5, 0);
   if(current_m1_bar_open <= 0 || current_m5_bar_open <= 0)
      return;

   if(g_last_m1_bar_open == 0 || g_last_m5_bar_open == 0)
   {
      g_last_m1_bar_open = current_m1_bar_open;
      g_last_m5_bar_open = current_m5_bar_open;
      return;
   }

   bool has_new_m1_bar = (current_m1_bar_open != g_last_m1_bar_open);
   bool has_new_m5_bar = (current_m5_bar_open != g_last_m5_bar_open);

   if(has_new_m1_bar)
   {
      g_last_m1_bar_open = current_m1_bar_open;
      ProcessClosedM1Bar();
   }

   if(has_new_m5_bar)
   {
      g_last_m5_bar_open = current_m5_bar_open;
   }
}
