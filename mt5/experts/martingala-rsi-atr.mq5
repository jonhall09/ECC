//+------------------------------------------------------------------+
//| Martingala RSI + ATR                                              |
//| Reglas tomadas del video de Hobbiecode (zqwzMfRs0kY).             |
//| [VIDEO] = dicho en el video.  [SUPUESTO] = no se dice; revisar.   |
//| ALTO RIESGO: probar solo en Strategy Tester y en cuenta demo.     |
//+------------------------------------------------------------------+
#property copyright "Uso personal"
#property version   "1.10"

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

input group "Lote"
input double          InpLotePor10k  = 0.01;         // Lote inicial por cada 10.000 de balance [SUPUESTO]
input bool            InpLoteFijo    = false;        // true = usar siempre el valor anterior como lote fijo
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

const int NIVELES_MAX  = 4;
const int PAUSA_SEG    = 5;

CTrade   g_trade;
int      g_rsi = INVALID_HANDLE;
int      g_atr = INVALID_HANDLE;
datetime g_ultimaVela = 0;
datetime g_ultimoIntento[2];
bool     g_cerrando[2];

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
void Gestionar(const ENUM_POSITION_TYPE tipo, const bool senal, const double atr)
  {
   const int  lado   = (int)tipo;
   const bool compra = (tipo == POSITION_TYPE_BUY);
   Cesta c;
   LeerCesta(tipo, c);

   if(c.niveles == 0)
     {
      g_cerrando[lado] = false;
      if(senal)
         AbrirNivel(tipo, 1);
      return;
     }

   const double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   const double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   const bool stop = (c.flotante <= -AccountInfoDouble(ACCOUNT_BALANCE) * InpStopCesta / 100.0);
   const bool objetivo = compra ? (bid >= c.precioMedio + InpAtrSalida * atr)
                                : (ask <= c.precioMedio - InpAtrSalida * atr);
   // Un cierre a medias se termina aunque el precio cambie.
   if(g_cerrando[lado] || stop || objetivo)
     {
      if(stop && !g_cerrando[lado])
         Print("Stop de cesta alcanzado: ", c.flotante);
      g_cerrando[lado] = true;
      CerrarCesta(tipo);
      return;
     }

   if(c.niveles >= NIVELES_MAX)
      return;
   // Si cerraste tu operacion original, no se amplia la cesta: solo se gestiona la salida.
   if(InpModo == SEMIAUTOMATICO && !c.baseManual)
      return;
   const bool lejos = compra ? (ask <= c.ultimoPrecio - InpAtrDistancia * atr)
                             : (bid >= c.ultimoPrecio + InpAtrDistancia * atr);
   if(lejos)
      AbrirNivel(tipo, c.niveles + 1, InpModo == SEMIAUTOMATICO ? c.loteBase : 0.0);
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
      || InpLotePor10k <= 0.0 || InpStopCesta <= 0.0 || InpStopCesta > 100.0)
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
     }
   g_ultimaVela = iTime(_Symbol, InpTimeframe, 0); // espera a la siguiente vela
   if(InpModo == SEMIAUTOMATICO)
      Print("Modo semiautomatico: gestiona tus operaciones manuales en ", _Symbol);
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
   // Indicadores de la ultima vela cerrada (indice 1).
   double rsi[1];
   double atr[1];
   if(CopyBuffer(g_rsi, 0, 1, 1, rsi) != 1 || CopyBuffer(g_atr, 0, 1, 1, atr) != 1 || atr[0] <= 0.0)
      return;

   const datetime vela = iTime(_Symbol, InpTimeframe, 0);
   const bool nueva = (vela != 0 && vela != g_ultimaVela);
   if(nueva)
      g_ultimaVela = vela;

   Gestionar(POSITION_TYPE_BUY,
             InpModo == AUTOMATICO && nueva && InpDireccion != SOLO_VENTAS && rsi[0] <= InpRsiCompra, atr[0]);
   Gestionar(POSITION_TYPE_SELL,
             InpModo == AUTOMATICO && nueva && InpDireccion != SOLO_COMPRAS && rsi[0] >= InpRsiVenta, atr[0]);
  }
//+------------------------------------------------------------------+
