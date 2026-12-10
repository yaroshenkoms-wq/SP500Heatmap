import Foundation
@testable import SP500Heatmap

/// Выдуманные выгрузки брокеров (без личных данных) в тех форматах, которые читают разборщики.
enum PfImportFixtures {
    static let ibkrActivity = """
    Statement,Header,Field Name,Field Value
    Statement,Data,BrokerName,Interactive Brokers LLC
    Trades,Header,DataDiscriminator,Asset Category,Currency,Symbol,Date/Time,Quantity,T. Price,C. Price,Proceeds,Comm/Fee,Basis,Realized P/L,MTM P/L,Code
    Trades,Data,Order,Stocks,USD,AAPL,"2024-03-05, 09:31:12",10,180.5,181.2,-1805,-1,1806,0,7,O
    Trades,Data,Order,Stocks,USD,AAPL,"2024-04-10, 15:02:41",-4,172.25,171,689,-1,-722,-34,-5,C
    Trades,Data,Order,Stocks,EUR,SAP,"2024-05-02, 10:15:00","1,000",170.1,171,-170100,-12.5,170112.5,0,900,O
    Trades,Data,Order,Equity and Index Options,USD,AAPL 240621C00200000,"2024-05-03, 10:15:00",1,2.5,2.6,-250,-1,251,0,10,O
    Trades,SubTotal,,Stocks,USD,AAPL,,6,,,,,,,,
    Dividends,Header,Currency,Date,Description,Amount
    Dividends,Data,USD,2024-05-16,AAPL(US0378331005) Cash Dividend USD 0.25 per Share (Ordinary Dividend),1.5
    Withholding Tax,Header,Currency,Date,Description,Amount,Code
    Withholding Tax,Data,USD,2024-05-16,AAPL(US0378331005) Cash Dividend USD 0.25 per Share - US Tax,-0.23,
    """

    static let ibkrFlex = """
    "ClientAccountID","CurrencyPrimary","AssetClass","Symbol","Description","ISIN","TradeDate","Quantity","TradePrice","IBCommission","Buy/Sell","TradeID"
    "U1234567","USD","STK","MSFT","MICROSOFT CORP","US5949181045","20240306","5","410.2","-1","BUY","778899"
    "U1234567","USD","STK","MSFT","MICROSOFT CORP","US5949181045","20240415","-2","420.0","-1","SELL","778900"
    "U1234567","USD","OPT","MSFT 240621C00450000","MSFT OPTION","","20240416","1","3","-1","BUY","778901"
    """

    static let tradeRepublic = """
    datetime,date,account_type,category,type,asset_class,name,symbol,shares,price,amount,fee,tax,currency,original_amount,original_currency,fx_rate,description,transaction_id,counterparty_name,counterparty_iban,payment_reference,mcc_code
    2024-03-04T09:10:11.000Z,2024-03-04,DEFAULT,TRADING,BUY,STOCK,Apple,US0378331005,2.5,175.2,-438,-1,0,EUR,,,,Apple Buy,tr-0001,,,,
    2024-04-08T11:00:00.000Z,2024-04-08,DEFAULT,TRADING,SELL,STOCK,Apple,US0378331005,-1,180,180,-1,-0.5,EUR,,,,Apple Sell,tr-0002,,,,
    2024-05-15T06:00:00.000Z,2024-05-15,DEFAULT,CASH,DIVIDEND,STOCK,Apple,US0378331005,1.5,0.2,0.26,0,-0.04,EUR,,,,Dividend,tr-0003,,,,
    2024-05-20T06:00:00.000Z,2024-05-20,DEFAULT,CASH,CARD_TRANSACTION,,Coffee,,,,-3.5,0,0,EUR,,,,Card,tr-0004,,,,
    """

    static let degiroTransactions = """
    Fecha,Hora,Producto,ISIN,Bolsa de referencia,Centro de ejecución,Número,Precio,,Valor local,,Valor EUR,Tipo de cambio,Costes de transacción,Total,ID Orden
    15-03-2024,09:30,ISHARES CORE MSCI WORLD UCITS ETF,IE00B4L5Y983,EAM,XAMS,10,"98,52",EUR,"-985,20",EUR,"-985,20",,"-1,00","-986,20",ord-001
    20-03-2024,15:45,APPLE INC,US0378331005,NDQ,XNAS,5,"175,30",USD,"-876,50",USD,"-806,42","1,0869","-1,00","-807,42",ord-002
    25-03-2024,10:00,APPLE INC,US0378331005,NDQ,XNAS,-2,"178,00",USD,"356,00",USD,"327,62","1,0869","-1,00","326,62",ord-003
    """

    static let degiroAccount = """
    Fecha,Hora,Fecha valor,Producto,ISIN,Descripción,Tipo de cambio,Variación,,Saldo,,ID Orden
    16-05-2024,08:00,15-05-2024,APPLE INC,US0378331005,Dividendo,"1,0800",USD,"1,50","USD","101,50",
    16-05-2024,08:00,15-05-2024,APPLE INC,US0378331005,Retención del dividendo,"1,0800",USD,"-0,23","USD","100,00",
    17-05-2024,08:00,17-05-2024,,,Ingreso,,EUR,"500,00",EUR,"600,00",
    """

    static let etoroClosed = """
    Position ID,Action,Copy Trader Name,Amount,Units,Open Date,Close Date,Leverage,Spread,Profit,Open Rate,Close Rate,Take profit rate,Stop lose rate,Rollover Fees and Dividends,Is Real,Long / Short,ISIN,Notes
    2001,Buy NVDA,,1000,2,05/02/2024 14:22:10,20/03/2024 16:00:00,1,0,150,500,575,0,0,0,Real,Long,US67066G1040,
    2002,Buy Tesla Motors,,500,2.5,10/02/2024 10:00:00,11/03/2024 10:00:00,1,0,-50,200,180,0,0,0,Real,Long,US88160R1014,
    2003,Buy EURUSD,,500,1000,10/02/2024 10:00:00,11/03/2024 10:00:00,10,0,5,1.1,1.2,0,0,0,Real,Long,,
    """

    static let revolut = """
    Date,Ticker,Type,Quantity,Price per share,Total Amount,Currency,FX Rate
    2024-03-05T14:22:10.123Z,TSLA,BUY - MARKET,2,USD 190.50,USD 381.00,USD,1.09
    2024-04-02T09:00:00.000Z,TSLA,SELL - MARKET,1,USD 200.25,USD 200.25,USD,1.08
    2024-04-15T00:00:00.000Z,KO,DIVIDEND,,,USD 0.80,USD,1.07
    2024-04-16T00:00:00.000Z,,CASH TOP-UP,,,USD 1000,USD,1.07
    """

    static let xtb = """
    ID,Type,Time,Symbol,Comment,Amount
    1001,Stock purchase,05.03.2024 14:30:22,SAN.ES,OPEN BUY 100 @ 3.85,-385.00
    1002,Stock purchase,06.03.2024 10:00:00,AAPL.US,OPEN BUY 1.5/2 @ 170.20,-255.30
    1003,Stock sale,10.04.2024 10:00:00,SAN.ES,CLOSE BUY 40 @ 4.10,164.00
    1004,Dividend,15.05.2024 08:00:00,AAPL.US,AAPL.US USD 0.2500/ SHR,0.38
    1005,Withholding tax,15.05.2024 08:00:00,AAPL.US,AAPL.US USD 0.2500/ SHR WHT 15%,-0.06
    1006,Deposit,15.05.2024 09:00:00,,Transfer,1000.00
    """

    static let schwab = """
    "Transactions  for account XXXX-1234 as of 03/16/2024 21:03:07 ET"
    "Date","Action","Symbol","Description","Quantity","Price","Fees & Comm","Amount"
    "03/15/2024 as of 03/14/2024","Buy","VTI","VANGUARD TOTAL STOCK MKT ETF","10","$255.10","$0.00","-$2,551.00"
    "03/20/2024","Sell","VTI","VANGUARD TOTAL STOCK MKT ETF","4","$260.00","$0.05","$1,039.95"
    "03/28/2024","Qualified Dividend","VTI","VANGUARD TOTAL STOCK MKT ETF","","","","$4.20"
    "03/28/2024","NRA Tax Adj","VTI","VANGUARD TOTAL STOCK MKT ETF","","","","-$0.63"
    "03/29/2024","Buy to Open","AAPL 06/21/2024 200.00 C","CALL APPLE","1","$2.50","$0.65","-$250.65"
    "Transactions Total","","","","","","","$-1,761.70"
    """

    static let fidelity = """

    Run Date,Action,Symbol,Security Description,Security Type,Quantity,Price ($),Commission ($),Fees ($),Accrued Interest ($),Amount ($),Settlement Date
    03/15/2024,YOU BOUGHT APPLE INC (AAPL) (Cash),AAPL,APPLE INC,Cash,10,172.50,0,0,,-1725.00,03/18/2024
    03/25/2024,YOU SOLD MICROSOFT CORP (MSFT) (Cash),MSFT,MICROSOFT CORP,Cash,-3,420.00,0,0.03,,1259.97,03/27/2024
    03/28/2024,DIVIDEND RECEIVED,AAPL,APPLE INC,Cash,0,,,,,2.40,
    03/28/2024,NON-RESIDENT TAX,AAPL,APPLE INC,Cash,0,,,,,-0.36,

    "The data and information in this spreadsheet is provided to you solely for your use."
    "Date downloaded 03/29/2024 10:00 am"
    """

    static let robinhood = """
    "Activity Date","Process Date","Settle Date","Instrument","Description","Trans Code","Quantity","Price","Amount"
    "3/5/2024","3/5/2024","3/7/2024","AMD","Advanced Micro Devices","Buy","10","$180.25","($1,802.50)"
    "4/9/2024","4/9/2024","4/11/2024","AMD","Advanced Micro Devices","Sell","4","$170.00","$680.00"
    "5/1/2024","5/1/2024","5/1/2024","KO","Coca-Cola Cash Div","CDIV","","","$2.10"
    "5/1/2024","5/1/2024","5/1/2024","KO","Coca-Cola Div Tax","DTAX","","","($0.32)"
    "5/2/2024","5/2/2024","5/2/2024","","ACH Deposit","ACH","","","$500.00"

    "Response time: please contact support for details."
    """

    static let yahoo = """
    Symbol,Current Price,Date,Time,Change,Open,High,Low,Volume,Trade Date,Purchase Price,Quantity,Commission,High Limit,Low Limit,Comment
    AAPL,190.5,2024/03/01,16:00 EST,1.2,189,191,188,1000000,20240105,180.1,10,1.5,,,
    SAN.MC,3.9,2024/03/01,17:35 CET,0.01,3.88,3.92,3.85,2000000,20231120,3.6,200,,,,
    MSFT,410,2024/03/01,16:00 EST,2,408,412,407,900000,,,,,,,
    """

    static let generic = """
    Fecha;Operación;Valor;Cantidad;Precio;Divisa;Comisión
    15/03/2024;Compra;SAN.MC;100;3,85;EUR;1,5
    22/03/2024;Venta;SAN.MC;40;4,10;EUR;1,5
    25/03/2024;Dividendo;SAN.MC;60;0,10;EUR;
    """

    static let catalog: [PfCatalogEntry] = [
        PfCatalogEntry(t: "AAPL", n: "Apple Inc.", i: "sp500", s: "Information Technology"),
        PfCatalogEntry(t: "MSFT", n: "Microsoft", i: "sp500", s: "Information Technology"),
        PfCatalogEntry(t: "NVDA", n: "Nvidia", i: "sp500", s: "Information Technology"),
        PfCatalogEntry(t: "TSLA", n: "Tesla", i: "sp500", s: "Consumer Discretionary"),
        PfCatalogEntry(t: "KO", n: "Coca-Cola", i: "sp500", s: "Consumer Staples"),
        PfCatalogEntry(t: "BRK-B", n: "Berkshire Hathaway", i: "sp500", s: "Financials"),
        PfCatalogEntry(t: "SAN.MC", n: "Banco Santander", i: "ibex35", s: "Financials"),
        PfCatalogEntry(t: "SAP.DE", n: "SAP", i: "dax40", s: "Information Technology"),
    ]
}
