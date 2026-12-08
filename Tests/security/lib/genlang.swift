import AppKit
// genlang OUT.pdf KIND: PDFs in more than one language, for «Traduci» (C3). Every text here is made up for the tests.
//   misto    one page: a heading and paragraphs in Italian, English, French, German and Spanish, an Italian paragraph
//            with English words in it, a short English label and a number alone
//   colonne  two pages in two columns, English on the left and French on the right, a French heading over both
//   tedesco  two pages all in German (a language other than the three of the wheel)
//   rumeno   one page in Italian with two paragraphs in Romanian (a language the system doesn't translate)
//   lingue   hostile: 60 paragraphs in 30 languages and scripts, one after another
//   tante    hostile: 4000 short blocks of words of several languages in a grid, 10 pages
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let kind = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "misto"

let it = "La biblioteca del quartiere apre ogni mattina alle nove e resta aperta fino a sera. I ragazzi vengono a studiare nella sala grande, mentre gli anziani leggono i giornali vicino alla finestra. Il sabato si organizzano letture ad alta voce per i bambini più piccoli."
let en = "The community garden was planted three years ago on an empty lot near the station. Every spring the neighbours meet to decide which vegetables to grow, and in summer they share the harvest with the families who live on the street."
let fr = "Le petit marché du village a lieu chaque mercredi sur la place de l'église. Les producteurs de la région y vendent du fromage, des fruits et du pain frais, et beaucoup d'habitants viennent surtout pour discuter avec leurs voisins."
let de = "Die neue Brücke über den Fluss wurde im vergangenen Herbst eröffnet. Seitdem fahren viel mehr Menschen mit dem Fahrrad zur Arbeit, weil der Weg in die Stadt jetzt kürzer und sicherer ist als früher."
let es = "El museo de la ciudad prepara una exposición sobre la historia del puerto. Los visitantes podrán ver fotografías antiguas, mapas de los barcos y objetos que las familias de pescadores han guardado durante muchos años."
let itWords = "Durante il meeting di lunedì il team ha discusso il budget del progetto e la deadline di marzo. Alla fine tutti hanno deciso di rimandare il lancio di due settimane, per avere più tempo per le prove."
let ro = "Biblioteca din cartier se deschide în fiecare dimineață la ora nouă și rămâne deschisă până seara. Tinerii vin să învețe în sala mare, iar bătrânii citesc ziarele lângă fereastră."
let de2 = "Am Wochenende findet auf dem Marktplatz ein kleines Fest statt. Die Kinder spielen auf der Wiese, während die Eltern Kuchen backen und Musik hören. Am Abend gehen alle gemeinsam zum See hinunter."

func text(_ ctx: CGContext, _ string: String, _ rect: CGRect, size: CGFloat = 11, bold: Bool = false) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let font = bold ? NSFont(name: "Helvetica-Bold", size: size)! : NSFont(name: "Helvetica", size: size)!
    NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: NSColor.black]).draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
}

var box = CGRect(x: 0, y: 0, width: 595, height: 842)
let ctx = CGContext(out as CFURL, mediaBox: &box, nil)!

/// Paragraphs down a column from the top, with a gap between them.
func column(_ items: [(String, Bool)], x: CGFloat, width: CGFloat, top: CGFloat = 780) {
    var y = top
    for (string, bold) in items {
        let size: CGFloat = bold ? 15 : 11
        let height = bold ? 22 : ceil(CGFloat(string.count) * 5.6 / width + 1) * 14
        text(ctx, string, CGRect(x: x, y: y - height, width: width, height: height), size: size, bold: bold)
        y -= height + 18
    }
}

switch kind {
case "misto":
    ctx.beginPage(mediaBox: &box)
    column([("Rapport annuel des associations", true), (it, false), (en, false), (fr, false), (de, false), (es, false), (itWords, false),
            ("Read more", false), ("2 450,75", false)], x: 60, width: 470)
    ctx.endPage()
case "colonne":
    for _ in 0..<2 {
        ctx.beginPage(mediaBox: &box)
        text(ctx, "Rapport de la commune", CGRect(x: 60, y: 770, width: 470, height: 24), size: 16, bold: true)
        column([(en, false), (en.replacingOccurrences(of: "three", with: "five"), false)], x: 60, width: 220, top: 740)
        column([(fr, false), (fr.replacingOccurrences(of: "mercredi", with: "samedi"), false)], x: 320, width: 220, top: 740)
        ctx.endPage()
    }
case "tedesco":
    for _ in 0..<2 {
        ctx.beginPage(mediaBox: &box)
        column([("Jahresbericht des Vereins", true), (de, false), (de2, false), (de, false)], x: 60, width: 470)
        ctx.endPage()
    }
case "rumeno":
    ctx.beginPage(mediaBox: &box)
    column([("Relazione delle associazioni", true), (it, false), (ro, false), (itWords, false), (ro, false)], x: 60, width: 470)
    ctx.endPage()
case "lingue":
    let samples = [it, en, fr, de, es, ro, itWords, de2,
                   "Het nieuwe station is groot en licht, en de treinen vertrekken elke tien minuten naar de stad.",
                   "O novo parque da cidade tem árvores altas, bancos à sombra e um lago onde as crianças brincam.",
                   "Den nya bron över floden öppnades i höstas och nu cyklar många fler människor till jobbet.",
                   "Nowa biblioteka w centrum miasta jest otwarta codziennie od rana do późnego wieczora.",
                   "Yeni kütüphane her sabah dokuzda açılıyor ve akşama kadar açık kalıyor.",
                   "Новая библиотека открывается каждое утро в девять часов и работает до вечера.",
                   "Η νέα βιβλιοθήκη ανοίγει κάθε πρωί στις εννέα και μένει ανοιχτή μέχρι το βράδυ.",
                   "Nová knihovna se otevírá každé ráno v devět hodin a zůstává otevřená až do večera.",
                   "Az új könyvtár minden reggel kilenckor nyit, és estig nyitva marad.",
                   "La nova biblioteca obre cada matí a les nou i es queda oberta fins al vespre.",
                   "Uusi kirjasto avautuu joka aamu yhdeksältä ja on auki iltaan asti.",
                   "Det nye biblioteket åpner hver morgen klokken ni og holder åpent til kvelden.",
                   "Nova knjižnica otvara se svako jutro u devet sati i ostaje otvorena do večeri.",
                   "Perpustakaan baru buka setiap pagi pukul sembilan dan tetap buka sampai malam.",
                   "Thư viện mới mở cửa mỗi sáng lúc chín giờ và đóng cửa vào buổi tối.",
                   "新しい図書館は毎朝九時に開き、夕方まで開いています。",
                   "新图书馆每天早上九点开门，一直开到晚上。",
                   "새 도서관은 매일 아침 아홉 시에 문을 열고 저녁까지 운영합니다.",
                   "ห้องสมุดใหม่เปิดทุกเช้าเวลาเก้าโมงและเปิดจนถึงตอนเย็น",
                   "नया पुस्तकालय हर सुबह नौ बजे खुलता है और शाम तक खुला रहता है।",
                   "המספרייה החדשה נפתחת כל בוקר בתשע ונשארת פתוחה עד הערב.",
                   "تفتح المكتبة الجديدة كل صباح في الساعة التاسعة وتبقى مفتوحة حتى المساء."]
    var n = 0
    for _ in 0..<6 {
        ctx.beginPage(mediaBox: &box)
        column((0..<10).map { k in (samples[(n + k) % samples.count], false) }, x: 60, width: 470)
        n += 10
        ctx.endPage()
    }
case "tante":
    let words = ["Haus", "maison", "casa", "house", "huis", "dom", "talo", "hus", "ev", "дом", "家", "집", "บ้าน", "घर", "بيت", "בית"]
    var k = 0
    for _ in 0..<10 {
        ctx.beginPage(mediaBox: &box)
        for row in 0..<50 {
            for col in 0..<8 {
                text(ctx, words[k % words.count] + " " + words[(k * 7 + 3) % words.count], CGRect(x: 30 + CGFloat(col) * 68, y: 800 - CGFloat(row) * 15.5, width: 66, height: 14), size: 8)
                k += 1
            }
        }
        ctx.endPage()
    }
default:
    fatalError("kind?")
}
ctx.closePDF()
