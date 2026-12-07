import Testing

@testable import DrakkarCore

struct CellFormatTests {
    private func shown(_ value: Double, _ code: String, date1904: Bool = false) -> String {
        CellFormat(code: code).format(value, date1904: date1904).text
    }

    @Test(
        "General is the shortest form in about eleven characters, scientific past them",
        arguments: [
            (42.0, "42"), (-1.5, "-1.5"), (0.1 + 0.2, "0.3"), (1_234_567.891234, "1234567.891"),
            (0.123456789012, "0.123456789"), (99_999_999_999, "99999999999"), (1e11, "1E+11"),
            (123_456_789_012, "1.23457E+11"), (0.000001, "1E-06"), (0, "0"),
        ]
    )
    func general(value: Double, text: String) {
        #expect(shown(value, "General") == text)
    }

    @Test("Fixed decimals and thousands round half away from zero, as Excel does")
    func decimalsAndThousands() {
        #expect(shown(1234.5, "0") == "1235")
        #expect(shown(1234.5, "0.00") == "1234.50")
        #expect(shown(1234.5, "#,##0") == "1,235")
        #expect(shown(1_234_567.5, "#,##0.00") == "1,234,567.50")
        #expect(shown(-1234.5, "#,##0.00") == "-1,234.50")
        #expect(shown(2.675, "0.00") == "2.68")
        #expect(shown(0.5, "#.00") == ".50")
        #expect(shown(1.5, "0.0#") == "1.5")
        #expect(shown(1_234_567, "#,##0,") == "1,235")
        #expect(shown(-0.001, "0.00") == "0.00")
    }

    @Test("Percents multiply by 100")
    func percents() {
        #expect(shown(0.256, "0%") == "26%")
        #expect(shown(0.256, "0.00%") == "25.60%")
        #expect(shown(-0.05, "0.0%") == "-5.0%")
    }

    @Test("Currency keeps its literal text, symbols in brackets and sections for negatives and zero")
    func currency() {
        #expect(shown(1234.5, "\"$\"#,##0.00") == "$1,234.50")
        #expect(shown(-5, "\"$\"#,##0.00") == "-$5.00")
        #expect(shown(1234.5, "[$€-407] #,##0.00") == "€ 1,234.50")
        #expect(shown(1234.5, "#,##0 \"₽\"") == "1,235 ₽")
        #expect(shown(-1234.5, "#,##0 \"₽\";-#,##0 \"₽\"") == "-1,235 ₽")
        #expect(shown(-5, "#,##0.00;(#,##0.00)") == "(5.00)")
        #expect(shown(-5, "#,##0.00_);[Red]\\(#,##0.00\\)") == "(5.00)")
        #expect(shown(0, "0;-0;\"zero\"") == "zero")
        #expect(CellFormat(id: 44, declared: [:]).format(1234.5, date1904: false).text == "$1,234.50")
        #expect(CellFormat(id: 44, declared: [:]).format(0, date1904: false).text == "$-")
    }

    @Test("Colors are dropped; fractions, scientific notation and conditions read as General")
    func unsupported() {
        #expect(shown(1.5, "[Red]0.00") == "1.50")
        #expect(shown(1.5, "# ?/?") == "1.5")
        #expect(shown(1500, "0.00E+00") == "1500")
        #expect(shown(150, "[>100]0;0.0") == "150")
        #expect(shown(7, "@") == "7")
        #expect(shown(7, "") == "7")
    }

    @Test("Dates and times read as ISO 8601; seconds only when the format has them")
    func dates() {
        #expect(shown(46037, "m/d/yyyy") == "2026-01-15")
        #expect(shown(46037, "dd/mm/yyyy") == "2026-01-15")
        #expect(shown(46037, "d-mmm-yy") == "2026-01-15")
        #expect(shown(46037.604166666, "m/d/yyyy h:mm") == "2026-01-15 14:30")
        #expect(shown(46037.604166666, "yyyy-mm-dd h:mm:ss") == "2026-01-15 14:30:00")
        #expect(shown(0.604166666, "h:mm") == "14:30")
        #expect(shown(0.604166666, "h:mm AM/PM") == "14:30")
        #expect(shown(0.3834, "mm:ss") == "09:12:06")
        #expect(shown(1.5, "[h]:mm:ss") == "36:00:00")
        #expect(shown(-1, "yyyy-mm-dd") == "-1")
        #expect(CellFormat(id: 14, declared: [:]).isDate)
        #expect(CellFormat(id: 22, declared: [:]).format(46037.5, date1904: false).text == "2026-01-15 12:00")
    }

    @Test("The 1900 system counts February 29, 1900, which never was; the 1904 system counts from 1904")
    func dateSystems() {
        #expect(shown(1, "yyyy-mm-dd") == "1900-01-01")
        #expect(shown(59, "yyyy-mm-dd") == "1900-02-28")
        #expect(shown(60, "yyyy-mm-dd") == "1900-02-29")
        #expect(shown(61, "yyyy-mm-dd") == "1900-03-01")
        #expect(shown(0, "yyyy-mm-dd") == "1900-01-00")
        #expect(shown(0, "yyyy-mm-dd", date1904: true) == "1904-01-01")
        #expect(shown(44575, "yyyy-mm-dd", date1904: true) == "2026-01-15")
        #expect(ExcelDate.serial(iso: "1900-02-28", date1904: false) == 59)
        #expect(ExcelDate.serial(iso: "1900-03-01", date1904: false) == 61)
        #expect(ExcelDate.serial(iso: "2026-01-15T14:30:00Z", date1904: false) == 46037 + 14.5 / 24)
        #expect(ExcelDate.serial(iso: "2026-01-15", date1904: true) == 44575)
    }
}
