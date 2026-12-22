//+------------------------------------------------------------------+
//| Martingala RSI + ATR                                              |
//| Reglas tomadas del video de Hobbiecode (zqwzMfRs0kY).             |
//| [VIDEO] = dicho en el video.  [SUPUESTO] = no se dice; revisar.   |
//| ALTO RIESGO: probar solo en Strategy Tester y en cuenta demo.     |
//+------------------------------------------------------------------+
#property copyright "Uso personal"
#property version   "1.50"

#include <Trade/Trade.mqh>

enum ENUM_DIRECCION
  {
   SOLO_COMPRAS = 0,
   SOLO_VENTAS  = 1,
   AMBAS        = 2
  };

enum ENUM_MODO
  {
   AUTOMATICO     = 0, // Automatico: entra por RSI
   SEMIAUTOMATICO = 1  // Semiautomatico: tu abres, el robot gestiona
  };

// SEMIAUTOMATICO: adopta las operaciones manuales (magico 0) de este simbolo,
// incluidas las que ya esten abiertas al ponerlo. Los niveles 2-4 se calculan
// sobre el lote que hayas abierto. No usa RSI, direccion ni InpLotePor10k.
input group "Modo"
input ENUM_MODO       InpModo        = AUTOMATICO;   // Modo de entrada [SEMI: peticion propia, no del video]

input group "Entrada"
input ENUM_TIMEFRAMES InpTimeframe   = PERIOD_H4;    // Temporalidad [VIDEO: H4]
input ENUM_DIRECCION  InpDireccion   = SOLO_COMPRAS; // Direccion [SUPUESTO]
input int             InpRsiPeriodo  = 14;           // Periodo RSI [SUPUESTO]
input double          InpRsiCompra   = 35.0;         // Comprar si RSI <= [VIDEO]
input double          InpRsiVenta    = 65.0;         // Vender si RSI >= [SUPUESTO: simetrico]

input group "Cesta"
input int             InpAtrPeriodo  = 14;           // Periodo ATR [SUPUESTO]
input double          InpAtrDistancia = 3.0;         // Distancia entre niveles en ATR [VIDEO]
input double          InpMult2       = 1.5;          // Nivel 2: x lote inicial [VIDEO]
input double          InpMult3       = 3.06;         // Nivel 3: x lote inicial [VIDEO: suena "306"]
input double          InpMult4       = 5.36;         // Nivel 4: x lote inicial [VIDEO: suena "536"]
input double          InpAtrSalida   = 0.10;         // Salida: precio medio + ATR x [VIDEO]
input double          InpStopCesta   = 40.0;         // Stop de cesta, % del balance [VIDEO: 40 USDJPY, 30 Nasdaq]

input int             InpNivelesMax  = 4;            // Niveles maximos, 1 a 4 [VIDEO: 4]
input double          InpStopAtr     = 0.0;          // Stop a N ATR tras el ultimo nivel (0 = no) [MEJORA]
input bool            InpEsperarTrasStop = false;    // Tras un stop, esperar a que el RSI salga de la zona [MEJORA]

// Con trailing activo no se usa InpAtrSalida. El nivel 1 mide desde la entrada;
// el nivel 2 o mas, desde el precio medio de la cesta.
// El stop se coloca en el broker, asi que sigue activo aunque MT5 se cierre.
input group "Trailing [MEJORA]"
input double          InpTrailActiva = 0.0;          // Nivel 1: activar con N ATR a favor (0 = no)
input double          InpTrailDistancia = 1.0;       // Nivel 1: distancia del trailing en ATR
input double          InpTrailActiva2 = 0.0;         // Nivel 2+: activar a N ATR del precio medio (0 = no)
input double          InpTrailDistancia2 = 0.5;      // Nivel 2+: distancia del trailing en ATR

// Se miden sobre la equity de TODA la cuenta, pero solo se cierran las
// posiciones que gestiona este robot. Usa valores por debajo del limite real:
// un hueco de precio puede superarlos. El dia cambia a las 00:00 del servidor.
// Para reactivar tras la perdida total: F3 en MT5 y borrar las variables MRA_.
input group "Limites de cuenta (fondeo)"
input double          InpPerdidaDiaria = 0.0;        // Perdida diaria maxima en dinero (0 = no)
input double          InpPerdidaTotal  = 0.0;        // Perdida total maxima en dinero (0 = no)
input double          InpCapitalInicial = 0.0;       // Capital inicial; 0 = medir desde el maximo de equity

input group "Lote"
input double          InpLotePor10k  = 0.01;         // Lote inicial por cada 10.000 de balance [SUPUESTO]
input bool            InpLoteFijo    = false;        // true = usar siempre el valor anterior como lote fijo
// Riesgo > 0 sustituye a los dos valores anteriores y exige InpStopAtr > 0.
// Solo modo automatico; en semiautomatico manda el lote que abras tu.
input double          InpRiesgoPct   = 0.0;          // % del balance que pierde la cesta si salta su stop (0 = no) [MEJORA]
input long            InpMagic       = 36900101;     // Numero magico

struct Cesta
  {
   int    niveles;
   double volumen;
   double precioMedio;
   double ultimoPrecio;
   double flotante;
   double loteBase;     // lote de la posicion mas antigua
   bool   baseManual;   // la mas antigua la abrio el usuario
  };

const int PAUSA_SEG    = 5;

CTrade   g_trade;
int      g_rsi = INVALID_HANDLE;
int      g_atr = INVALID_HANDLE;
datetime g_ultimaVela = 0;
datetime g_ultimoIntento[2];
bool     g_cerrando[2];
bool     g_espera[2];
datetime g_diaBloqueado = 0;
bool     g_totalBloqueado = false;

//+------------------------------------------------------------------+
string Clave(const string nombre)
  {
   return("MRA_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + "_" + nombre);
  }

//+------------------------------------------------------------------+
double BalanceInicioDia(const datetime hoy)
  {
   double resultado = 0.0;
   if(HistorySelect(hoy, TimeCurrent()))
      for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
        {
         const ulong deal = HistoryDealGetTicket(i);
         const long  tipo = HistoryDealGetInteger(deal, DEAL_TYPE);
         if(tipo != DEAL_TYPE_BUY && tipo != DEAL_TYPE_SELL)
            continue;
         resultado += HistoryDealGetDouble(deal, DEAL_PROFIT) + HistoryDealGetDouble(deal, DEAL_SWAP)
                      + HistoryDealGetDouble(deal, DEAL_COMMISSION);
        }
   return(AccountInfoDouble(ACCOUNT_BALANCE) - resultado);
  }

//+------------------------------------------------------------------+
void CerrarTodo(const string motivo)
  {
   Print("LIMITE DE CUENTA: ", motivo, ". Equity ", AccountInfoDouble(ACCOUNT_EQUITY));
   g_cerrando[0] = true;
   g_cerrando[1] = true;
  }

//+------------------------------------------------------------------+
//| true = no se permite abrir nada. Las referencias se guardan en    |
//| variables globales para sobrevivir a un reinicio.                 |
//+------------------------------------------------------------------+
bool LimiteAlcanzado()
  {
   const double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   const datetime hoy = TimeCurrent() - TimeCurrent() % 86400;

   if(InpPerdidaTotal > 0.0)
     {
      double referencia = InpCapitalInicial;
      if(InpCapitalInicial <= 0.0)
        {
         referencia = GlobalVariableGet(Clave("max"));
         if(equity > referencia)
           {
            referencia = equity;
            GlobalVariableSet(Clave("max"), equity);
           }
        }
      if(!g_totalBloqueado
         && (GlobalVariableGet(Clave("total")) > 0.0 || equity <= referencia - InpPerdidaTotal))
        {
         g_totalBloqueado = true;
         GlobalVariableSet(Clave("total"), 1.0);
         CerrarTodo("perdida total");
        }
     }

   if(InpPerdidaDiaria > 0.0)
     {
      if(GlobalVariableGet(Clave("dia")) != (double)hoy)
        {
         GlobalVariableSet(Clave("ref"), MathMax(BalanceInicioDia(hoy), equity));
         GlobalVariableSet(Clave("dia"), (double)hoy);
        }
      if(g_diaBloqueado != hoy
         && (GlobalVariableGet(Clave("bloq")) == (double)hoy
             || equity <= GlobalVariableGet(Clave("ref")) - InpPerdidaDiaria))
        {
         g_diaBloqueado = hoy;
         GlobalVariableSet(Clave("bloq"), (double)hoy);
         CerrarTodo("perdida diaria");
        }
     }
   return(g_totalBloqueado || g_diaBloqueado == hoy);
  }

//+------------------------------------------------------------------+
double Multiplicador(const int nivel)
  {
   switch(nivel)
     {
      case 2: return(InpMult2);
      case 3: return(InpMult3);
      case 4: return(InpMult4);
     }
   return(1.0);
  }

//+------------------------------------------------------------------+
double LoteNivel(const int nivel, const double loteManual = 0.0)
  {
   const double minimo = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   const double maximo = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   const double paso   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double base = InpLotePor10k;
   if(loteManual > 0.0)
      base = loteManual;
   else if(!InpLoteFijo)
      base *= AccountInfoDouble(ACCOUNT_BALANCE) / 10000.0;
   base = MathMax(base, minimo);
   double lote = MathRound(base * Multiplicador(nivel) / paso + 0.0000001) * paso;
   return(NormalizeDouble(MathMin(MathMax(lote, minimo), maximo), 8));
  }

//+------------------------------------------------------------------+
//| Lote inicial para que la cesta completa pierda ~InpRiesgoPct %    |
//| en su stop por ATR. Devuelve 0 si no se puede calcular.           |
//+------------------------------------------------------------------+
double LoteRiesgo(const double atr)
  {
   double distancia = 0.0; // perdida en precio por cada lote inicial
   for(int nivel = 1; nivel <= InpNivelesMax; nivel++)
      distancia += Multiplicador(nivel) * atr
                   * ((InpNivelesMax - nivel) * InpAtrDistancia + InpStopAtr);
   const double precio = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double porAtr = 0.0;
   if(!OrderCalcProfit(ORDER_TYPE_BUY, _Symbol, 1.0, precio, precio - atr, porAtr) || porAtr >= 0.0)
      return(0.0);
   const double perdidaPorLote = -porAtr * distancia / atr;
   const double dinero = AccountInfoDouble(ACCOUNT_BALANCE) * InpRiesgoPct / 100.0;
   const double paso   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   const double minimo = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   const double lote   = MathFloor(dinero / perdidaPorLote / paso + 0.0000001) * paso;
   if(lote >= minimo)
      return(lote);
   Print("AVISO: el lote minimo supera el riesgo pedido. Perdida estimada: ", minimo * perdidaPorLote);
   return(minimo);
  }

//+------------------------------------------------------------------+
bool EsPropia(const ENUM_POSITION_TYPE tipo)
  {
   const long magico = PositionGetInteger(POSITION_MAGIC);
   return(PositionGetString(POSITION_SYMBOL) == _Symbol
          && (magico == InpMagic || (InpModo == SEMIAUTOMATICO && magico == 0))
          && PositionGetInteger(POSITION_TYPE) == tipo);
  }

//+------------------------------------------------------------------+
void LeerCesta(const ENUM_POSITION_TYPE tipo, Cesta &c)
  {
   c.niveles = 0;
   c.volumen = 0.0;
   c.precioMedio = 0.0;
   c.ultimoPrecio = 0.0;
   c.flotante = 0.0;
   c.loteBase = 0.0;
   c.baseManual = false;
   long antigua = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(PositionGetTicket(i) == 0 || !EsPropia(tipo))
         continue;
      const double precio = PositionGetDouble(POSITION_PRICE_OPEN);
      const double vol    = PositionGetDouble(POSITION_VOLUME);
      const long abierta  = PositionGetInteger(POSITION_TIME_MSC);
      if(c.niveles == 0 || abierta < antigua)
        {
         antigua = abierta;
         c.loteBase = vol;
         c.baseManual = (PositionGetInteger(POSITION_MAGIC) == 0);
        }
      // El ultimo nivel es siempre el mas alejado en contra.
      if(c.niveles == 0)
         c.ultimoPrecio = precio;
      else
         c.ultimoPrecio = (tipo == POSITION_TYPE_BUY) ? MathMin(c.ultimoPrecio, precio)
                                                      : MathMax(c.ultimoPrecio, precio);
      c.niveles++;
      c.volumen     += vol;
      c.precioMedio += precio * vol;
      c.flotante    += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
     }
   if(c.volumen > 0.0)
      c.precioMedio /= c.volumen;
  }

//+------------------------------------------------------------------+
void CerrarCesta(const ENUM_POSITION_TYPE tipo)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      const ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !EsPropia(tipo))
         continue;
      if(!g_trade.PositionClose(ticket))
         Print("Error al cerrar posicion, codigo ", g_trade.ResultRetcode());
     }
  }

//+------------------------------------------------------------------+
//| Mueve el stop de toda la cesta, solo a favor.                     |
//+------------------------------------------------------------------+
void MoverTrailing(const ENUM_POSITION_TYPE tipo, const double entrada, const double atr,
                   const double activa, const double distancia)
  {
   const bool   compra = (tipo == POSITION_TYPE_BUY);
   const double precio = SymbolInfoDouble(_Symbol, compra ? SYMBOL_BID : SYMBOL_ASK);
   const double signo  = compra ? 1.0 : -1.0;
   if((precio - entrada) * signo < activa * atr)
      return;
   const double minima = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   double stop = precio - signo * MathMax(distancia * atr, minima);
   const double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tick > 0.0)
      stop = MathRound(stop / tick) * tick;
   stop = NormalizeDouble(stop, _Digits);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      const ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !EsPropia(tipo))
         continue;
      const double actual = PositionGetDouble(POSITION_SL);
      // Pasos de 0,05 ATR para no saturar al broker.
      if(actual > 0.0 && (stop - actual) * signo < 0.05 * atr)
         continue;
      if(!g_trade.PositionModify(ticket, stop, PositionGetDouble(POSITION_TP)))
         Print("Error al mover el trailing, codigo ", g_trade.ResultRetcode());
     }
  }

//+------------------------------------------------------------------+
void AbrirNivel(const ENUM_POSITION_TYPE tipo, const int nivel, const double loteManual = 0.0)
  {
   const int lado = (int)tipo;
   // Evita duplicar ordenes y saturar al broker si rechaza.
   if(TimeCurrent() - g_ultimoIntento[lado] < PAUSA_SEG)
      return;
   g_ultimoIntento[lado] = TimeCurrent();
   const double lote = LoteNivel(nivel, loteManual);
   const bool ok = (tipo == POSITION_TYPE_BUY) ? g_trade.Buy(lote, _Symbol)
                                               : g_trade.Sell(lote, _Symbol);
   const uint codigo = g_trade.ResultRetcode();
   if(!ok || (codigo != TRADE_RETCODE_DONE && codigo != TRADE_RETCODE_PLACED))
      Print("Error al abrir nivel ", nivel, ", codigo ", codigo);
  }

//+------------------------------------------------------------------+
void Gestionar(const ENUM_POSITION_TYPE tipo, const bool senal, const double atr, const bool bloqueado = false)
  {
   const int  lado   = (int)tipo;
   const bool compra = (tipo == POSITION_TYPE_BUY);
   Cesta c;
   LeerCesta(tipo, c);

   if(c.niveles == 0)
     {
      g_cerrando[lado] = false;
      if(senal && !bloqueado && !g_espera[lado])
        {
         const double lote = (InpRiesgoPct > 0.0) ? LoteRiesgo(atr) : 0.0;
         if(InpRiesgoPct <= 0.0 || lote > 0.0)
            AbrirNivel(tipo, 1, lote);
         else
            Print("No se pudo calcular el lote por riesgo; no se abre");
        }
      return;
     }

   const double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   const double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   const bool lejosStop = InpStopAtr > 0.0 && c.niveles >= InpNivelesMax
                          && (compra ? bid <= c.ultimoPrecio - InpStopAtr * atr
                                     : ask >= c.ultimoPrecio + InpStopAtr * atr);
   const bool stop = lejosStop
                     || (c.flotante <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpStopCesta / 100.0);
   const double activa    = (c.niveles == 1) ? InpTrailActiva : InpTrailActiva2;
   const double distancia = (c.niveles == 1) ? InpTrailDistancia : InpTrailDistancia2;
   const bool   trailing  = (activa > 0.0);
   const bool objetivo = trailing ? false : compra ? (bid >= c.precioMedio + InpAtrSalida * atr)
                                : (ask <= c.precioMedio - InpAtrSalida * atr);
   // Un cierre a medias se termina aunque el precio cambie.
   if(g_cerrando[lado] || stop || objetivo)
     {
      if(stop && !g_cerrando[lado])
        {
         Print("Stop de cesta alcanzado: ", c.flotante);
         g_espera[lado] = InpEsperarTrasStop;
        }
      g_cerrando[lado] = true;
      CerrarCesta(tipo);
      return;
     }

   if(trailing)
      MoverTrailing(tipo, c.precioMedio, atr, activa, distancia);
   if(bloqueado || c.niveles >= InpNivelesMax)
      return;
   // Si cerraste tu operacion original, no se amplia la cesta: solo se gestiona la salida.
   if(InpModo == SEMIAUTOMATICO && !c.baseManual)
      return;
   const bool lejos = compra ? (ask <= c.ultimoPrecio - InpAtrDistancia * atr)
                             : (bid >= c.ultimoPrecio + InpAtrDistancia * atr);
   if(lejos)
      AbrirNivel(tipo, c.niveles + 1, (InpModo == SEMIAUTOMATICO || InpRiesgoPct > 0.0) ? c.loteBase : 0.0);
  }

//+------------------------------------------------------------------+
int OnInit()
  {
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
     {
      Print("Este robot necesita una cuenta HEDGING");
      return(INIT_FAILED);
     }
   if(InpRsiPeriodo < 2 || InpAtrPeriodo < 1 || InpAtrDistancia <= 0.0 || InpAtrSalida < 0.0
      || InpMult2 <= 0.0 || InpMult3 <= 0.0 || InpMult4 <= 0.0
      || InpLotePor10k <= 0.0 || InpStopCesta <= 0.0 || InpStopCesta > 100.0
      || InpNivelesMax < 1 || InpNivelesMax > 4 || InpStopAtr < 0.0
      || InpPerdidaDiaria < 0.0 || InpPerdidaTotal < 0.0 || InpCapitalInicial < 0.0
      || InpTrailActiva < 0.0
      || (InpTrailActiva > 0.0 && (InpTrailDistancia <= 0.0 || InpTrailDistancia > InpTrailActiva))
      || InpTrailActiva2 < 0.0
      || (InpTrailActiva2 > 0.0 && (InpTrailDistancia2 <= 0.0 || InpTrailDistancia2 > InpTrailActiva2))
      || InpRiesgoPct < 0.0 || (InpModo == AUTOMATICO && InpRiesgoPct > 0.0 && InpStopAtr <= 0.0))
      return(INIT_PARAMETERS_INCORRECT);

   g_rsi = iRSI(_Symbol, InpTimeframe, InpRsiPeriodo, PRICE_CLOSE);
   g_atr = iATR(_Symbol, InpTimeframe, InpAtrPeriodo);
   if(g_rsi == INVALID_HANDLE || g_atr == INVALID_HANDLE)
      return(INIT_FAILED);

   g_trade.SetExpertMagicNumber((ulong)InpMagic);
   g_trade.SetTypeFillingBySymbol(_Symbol);
   g_trade.SetDeviationInPoints(20);

   for(int i = 0; i < 2; i++)
     {
      g_ultimoIntento[i] = 0;
      g_cerrando[i] = false;
      g_espera[i] = false;
     }
   g_diaBloqueado = 0;
   g_totalBloqueado = false;
   if(MQLInfoInteger(MQL_TESTER) != 0)
      GlobalVariablesDeleteAll("MRA_"); // cada backtest empieza de cero
   g_ultimaVela = iTime(_Symbol, InpTimeframe, 0); // espera a la siguiente vela
   if(InpModo == SEMIAUTOMATICO)
      Print("Modo semiautomatico: gestiona tus operaciones manuales en ", _Symbol);
   else if(InpRiesgoPct > 0.0)
      Print("Lote por riesgo: ", InpRiesgoPct, "% del balance por cesta");
   else
      Print("Lotes por nivel: ", LoteNivel(1), " / ", LoteNivel(2), " / ", LoteNivel(3), " / ", LoteNivel(4));
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(g_rsi != INVALID_HANDLE)
      IndicatorRelease(g_rsi);
   if(g_atr != INVALID_HANDLE)
      IndicatorRelease(g_atr);
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   // Primero los limites: no dependen de los indicadores.
   const bool bloqueado = LimiteAlcanzado();
   // Indicadores de la ultima vela cerrada (indice 1).
   double rsi[1];
   double atr[1];
   if(CopyBuffer(g_rsi, 0, 1, 1, rsi) != 1 || CopyBuffer(g_atr, 0, 1, 1, atr) != 1 || atr[0] <= 0.0)
     {
      if(g_cerrando[0])
         CerrarCesta(POSITION_TYPE_BUY);
      if(g_cerrando[1])
         CerrarCesta(POSITION_TYPE_SELL);
      return;
     }

   const datetime vela = iTime(_Symbol, InpTimeframe, 0);
   const bool nueva = (vela != 0 && vela != g_ultimaVela);
   if(nueva)
     {
      g_ultimaVela = vela;
      if(rsi[0] > InpRsiCompra)
         g_espera[0] = false;
      if(rsi[0] < InpRsiVenta)
         g_espera[1] = false;
     }

   Gestionar(POSITION_TYPE_BUY,
             InpModo == AUTOMATICO && nueva && InpDireccion != SOLO_VENTAS && rsi[0] <= InpRsiCompra, atr[0], bloqueado);
   Gestionar(POSITION_TYPE_SELL,
             InpModo == AUTOMATICO && nueva && InpDireccion != SOLO_COMPRAS && rsi[0] >= InpRsiVenta, atr[0], bloqueado);
  }
//+------------------------------------------------------------------+
