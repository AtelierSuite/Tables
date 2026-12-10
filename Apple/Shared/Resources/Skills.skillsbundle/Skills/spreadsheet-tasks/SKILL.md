---
name: spreadsheet-tasks
description: Use when the person asks, in any language, to add to, look something up in, total, summarise, change or share a spreadsheet or workbook in Tables, such as an expenses list, household budget (家計簿), log or inventory, for example "add taxi, ¥2,400 to my expenses", "how much did I spend on taxis this month?", 「経費にタクシー2,400円を追加して」 or 「今月の食費の合計は？」. Covers choosing the spreadsheet, placing values under the right headings, and multi-step requests such as finding rows, then totalling or exporting them.
---

# Working with spreadsheets in Tables

Tables works on spreadsheet files: Excel workbooks (.xlsx, .xlsm), CSV and TSV files, and Numbers documents. Each spreadsheet has one or more sheets. Most sheets have a row of column headings at the top, such as "Date", "Item" and "Amount", with one record per row below it.

## Choosing the spreadsheet

- If the person names a spreadsheet ("my expenses sheet", "the 2026 budget"), pass the matching Spreadsheet. Spreadsheets can be found by file name, sheet name or column heading, so "expenses" can match a file called "Household 2026" that has an "Expenses" sheet.
- If they say "this", "here" or name nothing, leave Spreadsheet empty. Tables then uses the spreadsheet open on screen.
- If a workbook has several sheets and the request is clearly about one of them, pass that sheet's name. Otherwise leave Sheet empty: Tables uses the sheet showing on screen, or the first sheet of a spreadsheet that isn't open.
- Look at the spreadsheet's Headings before acting, so you use the column names it really has.

## Adding a row

Use Add Row to Spreadsheet. Give each value as "Heading: value", using the spreadsheet's own headings:

- "Add taxi, ¥2,400 to my expenses" with headings Date, Item, Amount → entries "Date: 2026-12-10" (today's date), "Item: Taxi", "Amount: ¥2,400".
- Fill in a date column with today's date only if the sheet has one and the person didn't give another date. Write dates as year-month-day, such as "2026-12-10", whatever language the request is in.
- Keep currency symbols, units and the person's own wording. Tables reads numbers, dates and currencies as it would if typed, including Japanese amounts such as "2,400円" and "2万4千円".
- Requests in Japanese work the same way: use the sheet's own headings, such as "日付: 2026-12-10", "品目: タクシー", "金額: 2,400円".
- Don't invent values for columns the person said nothing about; leave them out.

## Finding and summarising

1. Use Find Rows in Spreadsheet to pick out records. Column can be a heading ("Item"), a letter ("B") or a number. Condition works like COUNTIF: "Taxi", ">1000", "<>Paid", "Tax*". Each result starts with its row number, followed by "Heading (column letter): value" pairs, for example "Row 5 — Item (B): Taxi, Amount (C): ¥2,400".
2. For totals, averages and counts, use Calculate in Spreadsheet with a formula rather than adding numbers up yourself, for example `=SUMIF(B:B,"Taxi",C:C)`, `=AVERAGE(C:C)`, `=COUNTIFS(A:A,">="&DATE(2026,12,1),B:B,"Taxi")`. Look up which column holds which heading first.
3. To answer a broad question ("how did I spend this month?"), use Get Spreadsheet Contents, then summarise in a few sentences: the main totals, the largest items and anything unusual. Contents stop at 500 rows; for a larger sheet, work from formulas or a narrower range.

## Changing cells

Use Set Cell in Spreadsheet for a single cell, such as correcting an amount. Find the row first, then join the column letter and the row number from the result: "Amount (C)" in "Row 5" is C5. Confirm with the person before overwriting a cell that already holds something, unless they asked for exactly that change.

## Sharing and charts

- To send data to another app or person, use Export Spreadsheet. Pick CSV for a sheet or range another app will read, or an Excel workbook to keep formatting and every sheet. Pass a Range to share only part, such as "A1:D1" with the heading row, or "5:9" for rows found earlier.
- Tables makes charts in the app. When the person asks for a chart, summarise the figures, then use Open Spreadsheet so they can add the chart there.

## Things to avoid

- Changes are saved to the file straight away, so do only what was asked.
- Files that Tables can only read (.xls, .ods and templates) can't be changed. Suggest opening them in Tables and saving them as a workbook.
- Don't guess a spreadsheet when several match. Ask which one the person means.
