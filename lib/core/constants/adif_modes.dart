/// Every MODE of the ADIF 3.1 specification (the Mode enumeration), with the
/// SUBMODEs each one has. Wavelog reads MODE and SUBMODE from the ADIF the app
/// sends, so a pair from here is logged as it is.
///
/// Modes without an entry in [kAdifSubmodes] have no submode.
const List<String> kAdifModes = [
  'AM', 'ARDOP', 'ATV', 'CHIP', 'CLO', 'CONTESTI', 'CW', 'DIGITALVOICE',
  'DOMINO', 'DYNAMIC', 'FAX', 'FM', 'FSK441', 'FT8', 'HELL', 'ISCAT', 'JT4',
  'JT6M', 'JT9', 'JT44', 'JT65', 'MFSK', 'MSK144', 'MT63', 'OLIVIA', 'OPERA',
  'PAC', 'PAX', 'PKT', 'PSK', 'PSK2K', 'Q15', 'QRA64', 'ROS', 'RTTY', 'RTTYM',
  'SSB', 'SSTV', 'T10', 'THOR', 'THRB', 'TOR', 'V4', 'VOI', 'WINMOR', 'WSPR',
];

const Map<String, List<String>> kAdifSubmodes = {
  'CHIP': ['CHIP64', 'CHIP128'],
  'CW': ['PCW'],
  'DIGITALVOICE': ['C4FM', 'DMR', 'DSTAR', 'FREEDV', 'M17'],
  'DOMINO': [
    'DOM-M', 'DOM4', 'DOM5', 'DOM8', 'DOM11', 'DOM16', 'DOM22', 'DOM44',
    'DOM88', 'DOMINOEX', 'DOMINOF',
  ],
  'DYNAMIC': ['VARA HF', 'VARA SATELLITE', 'VARA FM 1200', 'VARA FM 9600'],
  'HELL': [
    'FMHELL', 'FSKH105', 'FSKH245', 'FSKHELL', 'HELL80', 'HELLX5', 'HELLX9',
    'SLOWHELL',
  ],
  'ISCAT': ['ISCAT-A', 'ISCAT-B'],
  'JT4': ['JT4A', 'JT4B', 'JT4C', 'JT4D', 'JT4E', 'JT4F', 'JT4G'],
  'JT9': [
    'JT9-1', 'JT9-2', 'JT9-5', 'JT9-10', 'JT9-30', 'JT9A', 'JT9B', 'JT9C',
    'JT9D', 'JT9E', 'JT9F', 'JT9G', 'JT9H',
  ],
  'JT65': ['JT65A', 'JT65B', 'JT65B2', 'JT65C', 'JT65C2'],
  'MFSK': [
    'FST4', 'FST4W', 'FT4', 'JS8', 'JTMS', 'MFSK4', 'MFSK8', 'MFSK11',
    'MFSK16', 'MFSK22', 'MFSK31', 'MFSK32', 'MFSK64', 'MFSK64L', 'MFSK128',
    'MFSK128L', 'Q65',
  ],
  'OLIVIA': [
    'OLIVIA 4/125', 'OLIVIA 4/250', 'OLIVIA 8/250', 'OLIVIA 8/500',
    'OLIVIA 16/500', 'OLIVIA 16/1000', 'OLIVIA 32/1000',
  ],
  'OPERA': ['OPERA-BEACON', 'OPERA-QSO'],
  'PAC': ['PAC2', 'PAC3', 'PAC4'],
  'PAX': ['PAX2'],
  'PSK': [
    '8PSK125', '8PSK125F', '8PSK125FL', '8PSK250', '8PSK250F', '8PSK250FL',
    '8PSK500', '8PSK500F', '8PSK1000', '8PSK1000F', '8PSK1200F', 'FSK31',
    'PSK10', 'PSK31', 'PSK63', 'PSK63F', 'PSK63RC4', 'PSK63RC5', 'PSK63RC10',
    'PSK63RC20', 'PSK63RC32', 'PSK125', 'PSK125C12', 'PSK125R', 'PSK125RC10',
    'PSK125RC12', 'PSK125RC16', 'PSK125RC4', 'PSK125RC5', 'PSK250',
    'PSK250C6', 'PSK250R', 'PSK250RC2', 'PSK250RC3', 'PSK250RC5',
    'PSK250RC6', 'PSK250RC7', 'PSK500', 'PSK500C2', 'PSK500C4', 'PSK500R',
    'PSK500RC2', 'PSK500RC3', 'PSK500RC4', 'PSK800C2', 'PSK800RC2',
    'PSK1000', 'PSK1000C2', 'PSK1000R', 'PSK1000RC2', 'PSKAM10', 'PSKAM31',
    'PSKAM50', 'PSKFEC31', 'QPSK31', 'QPSK63', 'QPSK125', 'QPSK250',
    'QPSK500', 'SIM31',
  ],
  'QRA64': ['QRA64A', 'QRA64B', 'QRA64C', 'QRA64D', 'QRA64E'],
  'ROS': ['ROS-EME', 'ROS-HF', 'ROS-MF'],
  'RTTY': ['ASCI'],
  // USB first: the order the app has always shown
  'SSB': ['USB', 'LSB'],
  'THOR': [
    'THOR-M', 'THOR4', 'THOR5', 'THOR8', 'THOR11', 'THOR16', 'THOR22',
    'THOR25X4', 'THOR50X1', 'THOR50X2', 'THOR100',
  ],
  'THRB': ['THRB1', 'THRB2', 'THRB4', 'THRBX', 'THRBX1', 'THRBX2', 'THRBX4'],
  'TOR': ['AMTORFEC', 'GTOR', 'NAVTEX', 'SITORB'],
};
