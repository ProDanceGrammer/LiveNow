/// Product words -> the emoji a NEW category named after them gets
/// (`withSafeIcon` in `price_planner.dart`). Keys are folded like
/// `foldSearch` (lower case, Turkish ı/İ -> i, ’ -> '): Ukrainian, Russian,
/// Turkish and English stems. A key matches a WORD of the name that starts
/// with it; a key ending in `=` must be the whole word (short words such as
/// "мед" or "su"). The LONGEST matching key wins, so "кавун" beats "кав" and
/// "eggplant" beats "egg".
const kCategoryIconWords = <String, String>{
  // Fruit
  'апельсин': '🍊', 'мандарин': '🍊', 'клементин': '🍊', 'portakal': '🍊',
  'mandalina': '🍊', 'orange': '🍊', 'tangerine': '🍊',
  'яблук': '🍎', 'яблок': '🍎', 'elma': '🍎', 'apple': '🍎',
  'груш': '🍐', 'armut': '🍐', 'pear': '🍐',
  'банан': '🍌', 'muz=': '🍌', 'banana': '🍌',
  'виноград': '🍇', 'üzüm': '🍇', 'grape': '🍇',
  'полуниц': '🍓', 'клубник': '🍓', 'çilek': '🍓', 'strawberr': '🍓',
  'вишн': '🍒', 'черешн': '🍒', 'kiraz': '🍒', 'vişne': '🍒', 'cherr': '🍒',
  'лимон': '🍋', 'лайм': '🍋', 'limon': '🍋', 'lemon': '🍋', 'lime': '🍋',
  'персик': '🍑', 'абрикос': '🍑', 'нектарин': '🍑', 'şeftali': '🍑',
  'kayisi': '🍑', 'peach': '🍑', 'apricot': '🍑',
  'ананас': '🍍', 'ananas': '🍍', 'pineapple': '🍍',
  'кавун': '🍉', 'арбуз': '🍉', 'karpuz': '🍉', 'watermelon': '🍉',
  'диня': '🍈', 'дині': '🍈', 'дыня': '🍈', 'kavun': '🍈', 'melon': '🍈',
  'ківі': '🥝', 'киви': '🥝', 'kivi': '🥝', 'kiwi': '🥝',
  'авокадо': '🥑', 'avokado': '🥑', 'avocado': '🥑',
  'кокос': '🥥', 'coconut': '🥥',
  // Vegetables
  'помідор': '🍅', 'помидор': '🍅', 'томат': '🍅', 'domates': '🍅',
  'tomato': '🍅',
  'морк': '🥕', 'havuç': '🥕', 'carrot': '🥕',
  'карто': '🥔', 'patates': '🥔', 'potato': '🥔',
  'кукуруд': '🌽', 'кукуруз': '🌽', 'misir': '🌽', 'corn': '🌽',
  'брокол': '🥦', 'brokoli': '🥦', 'broccoli': '🥦',
  'капуст': '🥬', 'салат': '🥬', 'шпинат': '🥬', 'lahana': '🥬', 'marul': '🥬',
  'ispanak': '🥬', 'cabbage': '🥬', 'lettuce': '🥬', 'spinach': '🥬',
  'огір': '🥒', 'огур': '🥒', 'salatalik': '🥒', 'cucumber': '🥒',
  'баклажан': '🍆', 'patlican': '🍆', 'eggplant': '🍆',
  'перець': '🫑', 'перец': '🫑', 'biber': '🫑', 'pepper': '🫑',
  'цибул': '🧅', 'лук=': '🧅', 'soğan': '🧅', 'onion': '🧅',
  'часник': '🧄', 'чеснок': '🧄', 'sarimsak': '🧄', 'garlic': '🧄',
  'гриб': '🍄', 'mantar': '🍄', 'mushroom': '🍄',
  'зелен': '🌿', 'кріп': '🌿', 'укроп': '🌿', 'петрушк': '🌿', 'maydanoz': '🌿',
  'dereotu': '🌿', 'herb': '🌿',
  'горіх': '🥜', 'орех': '🥜', 'арахіс': '🥜', 'арахис': '🥜', 'findik': '🥜',
  'ceviz': '🥜', 'fistik': '🥜', 'nuts=': '🥜', 'peanut': '🥜',
  // Bakery, dairy, eggs
  'хліб': '🍞', 'хлеб': '🍞', 'ekmek': '🍞', 'bread': '🍞',
  'батон': '🥖', 'багет': '🥖', 'baget': '🥖', 'baguette': '🥖',
  'круасан': '🥐', 'круассан': '🥐', 'kruvasan': '🥐', 'croissant': '🥐',
  'сир': '🧀', 'сыр': '🧀', 'peynir': '🧀', 'cheese': '🧀',
  'яйц': '🥚', 'яйце': '🥚', 'яиц': '🥚', 'yumurta': '🥚', 'egg': '🥚',
  'молок': '🥛', 'молоч': '🥛', 'кефір': '🥛', 'кефир': '🥛', 'йогурт': '🥛',
  'süt': '🥛', 'kefir': '🥛', 'ayran': '🥛', 'yoğurt': '🥛', 'yogurt': '🥛',
  'milk': '🥛',
  'вершков': '🧈', 'tereyağ': '🧈', 'butter': '🧈',
  'олія': '🫒', 'олив': '🫒', 'олів': '🫒', 'zeytin': '🫒', 'olive': '🫒',
  // Meat, fish
  "м'яс": '🥩', 'мяс': '🥩', 'свинин': '🥩', 'яловичин': '🥩', 'говядин': '🥩',
  'фарш': '🥩', 'kiyma': '🥩', 'dana': '🥩', 'beef': '🥩', 'meat': '🥩',
  'pork': '🥩',
  'курк': '🍗', 'куряч': '🍗', 'курин': '🍗', 'курят': '🍗', 'tavuk': '🍗',
  'piliç': '🍗', 'chicken': '🍗',
  'ковбас': '🌭', 'колбас': '🌭', 'сосиск': '🌭', 'sucuk': '🌭', 'sosis': '🌭',
  'sausage': '🌭',
  'бекон': '🥓', 'pastirma': '🥓', 'bacon': '🥓',
  'риб': '🐟', 'рыб': '🐟', 'лосос': '🐟', 'balik': '🐟', 'somon': '🐟',
  'fish': '🐟', 'salmon': '🐟',
  'креветк': '🦐', 'karides': '🦐', 'shrimp': '🦐',
  // Pantry
  'макарон': '🍝', 'спагет': '🍝', 'makarna': '🍝', 'spagetti': '🍝',
  'spaghetti': '🍝',
  'рис': '🍚', 'pirinç': '🍚', 'rice': '🍚',
  'гречк': '🌾', 'крупа': '🌾', 'круп': '🌾', 'вівсян': '🌾', 'овсян': '🌾',
  'борошн': '🌾', 'bulgur': '🌾', 'yulaf': '🌾', 'oat': '🌾', 'flour': '🌾',
  'мед=': '🍯', 'меду=': '🍯', 'мёд': '🍯', 'bal=': '🍯', 'сироп': '🍯',
  'honey': '🍯',
  'цукор': '🍬', 'цукру': '🍬', 'сахар': '🍬', 'цукерк': '🍬', 'конфет': '🍬',
  'şeker': '🍬', 'sugar': '🍬', 'candy': '🍬',
  'шоколад': '🍫', 'çikolata': '🍫', 'chocolate': '🍫',
  'печив': '🍪', 'печень': '🍪', 'бісквіт': '🍪', 'bisküvi': '🍪',
  'kurabiye': '🍪', 'cookie': '🍪', 'biscuit': '🍪',
  'торт': '🍰', 'тістечк': '🍰', 'пирожн': '🍰', 'kek=': '🍰', 'cake': '🍰',
  'морозив': '🍦', 'морожен': '🍦', 'dondurma': '🍦',
  'чипс': '🍿', 'чіпс': '🍿', 'попкорн': '🍿', 'cips': '🍿', 'chips': '🍿',
  'popcorn': '🍿',
  'консерв': '🥫', 'соус': '🥫', 'кетчуп': '🥫', 'майонез': '🥫',
  'konserve': '🥫', 'ketçap': '🥫', 'sauce': '🥫',
  'сіль': '🧂', 'солі': '🧂', 'соль': '🧂', 'спеці': '🧂', 'специ': '🧂',
  'tuz=': '🧂', 'baharat': '🧂', 'salt': '🧂', 'spice': '🧂',
  // Drinks
  'кав': '☕', 'кофе': '☕', 'kahve': '☕', 'coffee': '☕',
  'чай': '🍵', 'çay': '🍵', 'tea=': '🍵',
  'пиво': '🍺', 'bira': '🍺', 'beer': '🍺',
  'вино': '🍷', 'şarap': '🍷', 'wine': '🍷',
  'горілк': '🥃', 'водк': '🥃', 'коньяк': '🥃', 'віскі': '🥃', 'виски': '🥃',
  'raki': '🥃', 'vodka': '🥃', 'whisk': '🥃',
  'сік': '🧃', 'сок=': '🧃', 'соку=': '🧃', 'suyu': '🧃', 'juice': '🧃',
  'вода=': '💧', 'води=': '💧', 'воду=': '💧', 'su=': '💧', 'water': '💧',
  'мінерал': '💧',
  'кола=': '🥤', 'cola': '🥤', 'лимонад': '🥤', 'газуван': '🥤', 'gazoz': '🥤',
  'soda': '🥤', 'енергет': '🥤',
  // Household, hygiene
  'мило': '🧼', 'мыло': '🧼', 'sabun': '🧼', 'soap': '🧼',
  'шампун': '🧴', 'дезодорант': '🧴', 'крем': '🧴', 'лосьйон': '🧴',
  'гель': '🧴', 'şampuan': '🧴', 'losyon': '🧴', 'shampoo': '🧴',
  'deodorant': '🧴', 'lotion': '🧴',
  'зубн': '🪥', 'diş': '🪥', 'toothpaste': '🪥', 'toothbrush': '🪥',
  'папір': '🧻', 'бумаг': '🧻', 'туалетн': '🧻', 'серветк': '🧻',
  'салфетк': '🧻', 'peçete': '🧻', 'tuvalet': '🧻', 'kağit': '🧻',
  'paper': '🧻', 'tissue': '🧻',
  'губк': '🧽', 'посуд': '🧽', 'sünger': '🧽', 'sponge': '🧽',
  'порош': '🧺', 'пральн': '🧺', 'deterjan': '🧺', 'çamaşir': '🧺',
  'detergent': '🧺', 'laundry': '🧺',
  'прибиран': '🧹', 'швабр': '🧹', 'віник': '🧹', 'веник': '🧹', 'cleaning': '🧹',
  'лампа': '💡', 'лампоч': '💡', 'ampul': '💡', 'bulb': '💡',
  'батарей': '🔋', 'pil=': '🔋', 'battery': '🔋',
  // Health
  'ліки': '💊', 'лікі': '💊', 'лекарств': '💊', 'таблет': '💊', 'вітамін': '💊',
  'витамин': '💊', 'аптек': '💊', 'ilaç': '💊', 'eczane': '💊', 'vitamin': '💊',
  'pharma': '💊', 'medicine': '💊',
  'лікар': '🏥', 'врач': '🏥', 'doktor': '🏥', 'hastane': '🏥', 'doctor': '🏥',
  'hospital': '🏥',
  'стоматол': '🦷', 'зуб=': '🦷', 'зуби=': '🦷', 'dentist': '🦷',
  // Clothes
  'одяг': '👕', 'одежд': '👕', 'футболк': '👕', 'сорочк': '👕', 'рубашк': '👕',
  'tişört': '👕', 'gömlek': '👕', 'shirt': '👕', 'clothes': '👕',
  'джинс': '👖', 'штан': '👖', 'брюк': '👖', 'pantolon': '👖', 'jeans': '👖',
  'сукн': '👗', 'плать': '👗', 'elbise': '👗', 'dress': '👗',
  'куртк': '🧥', 'пальт': '🧥', 'mont=': '🧥', 'ceket': '🧥', 'jacket': '🧥',
  'coat': '🧥',
  'шкарпет': '🧦', 'носк': '🧦', 'çorap': '🧦', 'socks': '🧦',
  'взутт': '👟', 'обув': '👟', 'кросівк': '👟', 'кроссовк': '👟',
  'ayakkabi': '👟', 'shoe': '👟', 'sneaker': '👟',
  // Children, pets
  'дитяч': '👶', 'детск': '👶', 'підгуз': '👶', 'подгуз': '👶', 'памперс': '👶',
  'bebek': '👶', 'baby': '👶',
  'іграшк': '🧸', 'игрушк': '🧸', 'oyuncak': '🧸', 'toy=': '🧸', 'toys': '🧸',
  'собак': '🐶', 'köpek': '🐶', 'dog=': '🐶',
  'кішк': '🐱', 'кошк': '🐱', 'kedi': '🐱', 'cat=': '🐱',
  'корм': '🐾', 'pet=': '🐾',
  // Transport, travel
  'таксі': '🚕', 'такси': '🚕', 'taksi': '🚕', 'taxi': '🚕', 'uber': '🚕',
  'автобус': '🚌', 'otobüs': '🚌', 'bus=': '🚌',
  'метро': '🚇', 'metro': '🚇',
  'бензин': '⛽', 'пальн': '⛽', 'дизел': '⛽', 'benzin': '⛽', 'yakit': '⛽',
  'fuel': '⛽', 'petrol': '⛽',
  'авто': '🚗', 'машин': '🚗', 'araba': '🚗', 'car=': '🚗',
  'квит': '🎫', 'билет': '🎫', 'bilet': '🎫', 'ticket': '🎫',
  'літак': '🛫', 'самолет': '🛫', 'uçak': '🛫', 'flight': '🛫',
  'готел': '🏨', 'отел': '🏨', 'otel': '🏨', 'hotel': '🏨',
  // Home, bills, services
  'оренд': '🏠', 'аренд': '🏠', 'квартир': '🏠', 'kira=': '🏠', 'rent=': '🏠',
  'комунал': '💡', 'електр': '💡', 'электр': '💡', 'elektrik': '💡',
  'electric': '💡',
  'газ=': '🔥', 'doğalgaz': '🔥',
  'інтернет': '🌐', 'интернет': '🌐', 'internet': '🌐', 'wifi': '🌐',
  'телефон': '📱', 'мобіл': '📱', 'telefon': '📱', 'phone': '📱',
  'кафе': '🍽', 'ресторан': '🍽', 'kafe': '🍽', 'restoran': '🍽', 'cafe': '🍽',
  'restaurant': '🍽',
  'піц': '🍕', 'пиц': '🍕', 'pizza': '🍕',
  'бургер': '🍔', 'burger': '🍔',
  'шаурм': '🌯', 'döner': '🌯', 'shawarma': '🌯',
  'суші': '🍣', 'суши': '🍣', 'sushi': '🍣',
  'доставк': '📦', 'посилк': '📦', 'kargo': '📦', 'delivery': '📦',
  'подар': '🎁', 'hediye': '🎁', 'gift': '🎁',
  'книг': '📚', 'kitap': '📚', 'book': '📚',
  'навчан': '🎓', 'курс': '🎓', 'kurs': '🎓', 'course': '🎓',
  'спорт': '💪', 'фітнес': '💪', 'фитнес': '💪', 'зал=': '💪', 'spor': '💪',
  'fitness': '💪', 'gym': '💪',
  'кіно': '🎬', 'кино': '🎬', 'sinema': '🎬', 'cinema': '🎬', 'movie': '🎬',
  'netflix': '🎬',
  'стриж': '💇', 'перукар': '💇', 'парикмах': '💇', 'kuaför': '💇',
  'berber': '💇', 'haircut': '💇',
  'ремонт': '🔧', 'інструмент': '🔧', 'tamir': '🔧', 'repair': '🔧',
  'підписк': '💳', 'подписк': '💳', 'комісі': '💳', 'abonelik': '💳',
  'komisyon': '💳', 'subscription': '💳',
  'банк': '🏦', 'banka': '🏦', 'bank': '🏦',
  'зарплат': '💰', 'maaş': '💰', 'salary': '💰',
  'квіт': '💐', 'цветы': '💐', 'çiçek': '💐', 'flower': '💐',
  'сигарет': '🚬', 'sigara': '🚬', 'cigarette': '🚬',
};

final _wordRe = RegExp(r"[\p{L}\p{N}']+", unicode: true);

/// The emoji for a name already folded by `foldSearch`, or null when no word
/// of it is known.
String? iconForFoldedName(String folded) {
  String? best;
  var bestLen = 0;
  // Ukrainian modifier-letter apostrophe (ʼ) is written as ' in the keys.
  for (final m in _wordRe.allMatches(folded.replaceAll('ʼ', "'"))) {
    final word = m.group(0)!;
    for (final e in kCategoryIconWords.entries) {
      final whole = e.key.endsWith('=');
      final key = whole ? e.key.substring(0, e.key.length - 1) : e.key;
      if (key.length <= bestLen) continue;
      if (whole ? word == key : word.startsWith(key)) {
        best = e.value;
        bestLen = key.length;
      }
    }
  }
  return best;
}
