@testable import DrakkarCore

/// Sources for the upstream coverage test, one per language coloured by a grammar.
///
/// Each one reaches as many patterns of its grammar's upstream highlight query as a realistic file can: keywords,
/// operators, literals, comments, declarations and calls, parsed without ERROR nodes. The JavaScript source also
/// reaches the JSX and parameter queries, TypeScript and TSX the JavaScript ones, C++ the C ones. Markdown carries
/// its inline syntax, which only it injects; JSDoc and Javadoc, injected into doc comments, are a doc comment each.
/// Dotenv is painted line by line and has no source here.
enum UpstreamCoverageFixtures {
    static let sources: [SyntaxLanguage: String] = [
        .python: python,
        .swift: swift,
        .javascript: javascript,
        .typescript: typescript,
        .tsx: tsx,
        .go: go,
        .rust: rust,
        .php: php,
        .ruby: ruby,
        .java: java,
        .kotlin: kotlin,
        .c: c,
        .cpp: cpp,
        .csharp: csharp,
        .shell: shell,
        .dockerfile: dockerfile,
        .make: make,
        .lua: lua,
        .sql: sql,
        .json: json,
        .yaml: yaml,
        .toml: toml,
        .html: html,
        .css: css,
        .markdown: markdown,
        .jsdoc: jsdoc,
        .javadoc: javadoc,
    ]

    private static let python = ##"""
        #!/usr/bin/env python3
        """Order processing: totals, retries and a small CLI."""

        from __future__ import annotations

        import asyncio
        import os.path as osp
        from dataclasses import dataclass, field
        from typing import Iterator

        MAX_RETRIES = 3
        _cache: dict[str, int] = {}
        counter = 0

        @dataclass(frozen=True)
        class Order:
            """One order with its lines."""

            id: int
            lines: list[float] = field(default_factory=list)

            @property
            def total(self) -> float:
                return sum(self.lines) * 1.2 if self.lines else 0.0

            @staticmethod
            def parse(raw: str) -> Order:
                number, *rest = raw.split(",")
                return Order(int(number), [float(x) for x in rest])

        def lines(path: str) -> Iterator[str]:
            with open(path, encoding="utf-8") as handle:
                for line in handle:
                    if not line.strip() or line.startswith("#"):
                        continue
                    if line == "__END__":
                        break
                    yield line.rstrip("\n")

        async def fetch(order_id: int, *, retries: int = MAX_RETRIES) -> bytes | None:
            global counter
            attempt = 0

            def bump() -> None:
                nonlocal attempt
                attempt += 1

            while attempt < retries:
                try:
                    await asyncio.sleep(0.1 * 2**attempt)
                    return b"\x00\x01" + rf"{order_id}\d".encode()
                except (TimeoutError, OSError) as error:
                    print(f"retry {attempt}: {error!r:>10}", file=None)
                    bump()
                finally:
                    counter += 1
            raise RuntimeError("gave up")

        def stats(values: list[int]) -> dict[str, object]:
            total = 0
            total -= 1
            total *= 2
            total **= 2
            total /= 1
            total //= 1
            total %= 7
            total &= 0xFF
            total |= 0o17
            total ^= 0b1
            total <<= 1
            total >>= 1
            total += len(values)
            matrix = None
            if matrix is not None:
                matrix @= matrix
            flags = ~total & 3 | 4 ^ 5
            shifted = (total << 2) >> 1
            ratio = total / 3 - total // 3 + total % 2 * 1e-3 + 2j
            checks = [
                total < 1,
                total <= 2,
                total > 3,
                total >= 4,
                total == 5,
                total != 6,
                1 in values,
                2 not in values,
                values is None,
                True and False or not None,
            ]
            assert all(checks) or any(checks), "never"
            del _cache["x"]
            if (n := len(values)) > 10:
                pass
            elif n == 0:
                return {}
            else:
                n = abs(n)
            square = lambda x: x**2
            match values:
                case [first, *_]:
                    label = "first"
                case _:
                    label = "empty"
            return {"flags": flags, "shifted": shifted, "ratio": ratio, "square": square(n), "label": label}

        if __name__ == "__main__":
            print(osp.basename(__file__), Order.parse("1,2.5").total)
            asyncio.run(fetch(1))
        """##

    private static let swift = ##"""
        #!/usr/bin/env swift
        // Inventory: items, a store actor and a few helpers.
        import Foundation
        #if canImport(AppKit)
        import AppKit

        let tint: NSColor = #colorLiteral(red: 0.9, green: 0.5, blue: 0.2, alpha: 1)
        #endif

        #warning("Move the store to its own module")

        infix operator <~>: AdditionPrecedence
        postfix operator ++
        prefix operator --

        /// One line of stock.
        public struct Item: Hashable, Sendable {
            public let id: Int
            public var name: String {
                didSet { print("renamed from \(oldValue)") }
                willSet { assert(!newValue.isEmpty) }
            }
            @Clamped(0...100) var quantity: Int = 0
            private(set) var tags: [String] = []

            static func <~> (lhs: Item, rhs: Item) -> Item { lhs }
            mutating func tag(_ tag: String) { tags.append(tag) }
            static postfix func ++ (item: inout Item) { item.quantity += 1 }
            static prefix func -- (item: inout Item) { item.quantity -= 1 }
        }

        public protocol Store: AnyObject {
            associatedtype Element: Hashable
            var count: Int { get }
            var title: String { get set }
            func add(_ element: Element) async throws
        }

        indirect enum Expr {
            case value(Int)
            case sum(Expr, Expr)
        }

        enum StoreError: Error {
            case missing(id: Int)
            case full
        }

        @propertyWrapper
        struct Clamped {
            private var value: Int
            private let range: ClosedRange<Int>
            init(wrappedValue: Int, _ range: ClosedRange<Int>) {
                self.range = range
                value = min(max(wrappedValue, range.lowerBound), range.upperBound)
            }
            var wrappedValue: Int {
                get { value }
                set { value = min(max(newValue, range.lowerBound), range.upperBound) }
            }
        }

        @freestanding(expression)
        macro stringify<T>(_ value: T) -> (T, String) =
            #externalMacro(module: "InventoryMacros", type: "StringifyMacro")

        /**
         Keeps items in memory.
         */
        @MainActor
        open class Inventory: NSObject {
            private var items: [Int: Item] = [:]
            weak var delegate: AnyObject?
            unowned let owner: NSObject
            lazy var formatter = NumberFormatter()

            required init(owner: NSObject) {
                self.owner = owner
                super.init()
            }

            convenience override init() {
                self.init(owner: NSObject())
            }

            deinit {
                items.removeAll()
            }

            subscript(id: Int) -> Item? {
                get { items[id] }
                _modify { yield &items[id] }
            }

            nonisolated func describe() -> String { "Inventory" }

            final func add(_ item: Item, replacing: Bool = false) throws {
                guard replacing || items[item.id] == nil else {
                    throw StoreError.missing(id: item.id)
                }
                items[item.id] = item
            }

            @objc dynamic func refresh(_ sender: Any?) {
                let action = #selector(refresh(_:))
                let path = #keyPath(Inventory.delegate)
                print(action, path, #file, #line, #function)
            }

            func total<S: Sequence>(of items: S) -> Int where S.Element == Item, S: Collection {
                items.reduce(0) { sum, item in sum + item.quantity }
            }

            func names(matching query: some StringProtocol) -> [any CustomStringConvertible] {
                let regex = /\d+[a-z]*/
                return items.values.filter { $0.name.contains(regex) || $0.name.hasPrefix(String(query)) }.map(\.name)
            }

            func run(_ ids: [Int]) async -> Int {
                var n = 0x1F + 0o17 + 0b101 + 42
                n += 1
                n -= 1
                n *= 2
                n /= 2
                n %= 3
                let mask = (n << 1) >> 1 & 3 | 4 ^ ~5
                let flags = [n < 1, n > 2, n <= 3, n >= 4, n == 5, n != 6, !(n % 2 == 0) && true || false]
                let same = delegate === owner || delegate !== owner
                let ratio = 1.5e3 * Double(n) - 0.5 / 2
                let first = ids.first ?? -1
                let range = 0..<10
                let closed = 1...3
                let label = n > 0 ? "positive" : "zero"
                let forced = items[first]!
                let cast = delegate as? Inventory
                outer: for id in ids where id > 0 {
                    switch id {
                    case 1:
                        fallthrough
                    case 2..<5:
                        continue outer
                    default:
                        break outer
                    }
                }
                for _ in range {
                    n += 1
                }
                repeat {
                    n -= 1
                } while n > 0
                if #available(macOS 14, *) {
                    print("modern")
                } else if let cast {
                    print(cast)
                }
                do {
                    try await Task.sleep(nanoseconds: 1_000)
                    _ = try? add(forced)
                } catch is CancellationError {
                    return 0
                } catch {
                    print("failed: \(error)\n")
                }
                let raw = #"C:\path \#(n)"#
                let poem = """
                    Items: \(items.count)
                    Done\t
                    """
                let unsafeCount = unsafe ids.withUnsafeBufferPointer { $0.count }
                print(mask, flags, same, ratio, range, closed, label, raw, poem, nil as Int?, cast as Any, unsafeCount)
                return n
            }
        }

        extension Inventory: @unchecked Sendable {
            typealias ID = Int
        }
        """##

    private static let javascript = #"""
        #!/usr/bin/env node
        // Cart widget: totals, a store and its view.
        import React, { useState as useLocalState } from "react";
        import * as path from "node:path";
        import { createRequire } from "node:module";
        import defaults from "./defaults.json" with { type: "json" };

        const require = createRequire(import.meta.url);
        const legacy = require("./legacy.cjs");

        export const MAX_ITEMS = 10;
        let counter = 0;
        var DEBUG = undefined;

        /**
         * Sums the prices of the items.
         * @param {Array<{price: number}>} items The cart lines.
         * @returns {number} The total.
         */
        export function total(items, [first, second], { tax, rate: fee }, ...rest) {
          return items.reduce((sum, item) => sum + item.price, 0) * (1 + tax) + fee;
        }

        const format = function formatPrice(value) {
          return `${value.toFixed(2)} €\n`;
        };

        const double = (n) => n * 2;
        let handler;
        handler = async () => await fetch("/api");

        export default class Cart extends Map {
          static #instances = 0;
          items = [];

          constructor() {
            super();
            if (!new.target) throw new TypeError("call with new");
            Cart.#instances++;
          }

          get size() {
            return this.items.length;
          }

          set size(value) {
            this.items.length = value;
          }

          async *lines() {
            for (const item of this.items) yield item;
          }

          static create() {
            return new Cart();
          }
        }

        Cart.prototype.clear = function () {
          this.items = [];
        };

        const api = {
          load: async (id) => fetch(`/cart/${id}`),
          save() {
            return null;
          },
          ...defaults,
        };

        export const exported = { api, legacy, double, handler, DEBUG };

        function stats(a, b) {
          let n = a + b - a * b / 2 % 3 ** 2;
          n += 1;
          n -= 1;
          n *= 2;
          n /= 2;
          n %= 5;
          n **= 2;
          n <<= 1;
          n >>= 1;
          n >>>= 1;
          n &= 3;
          n |= 4;
          n ^= 1;
          n++;
          n--;
          const bits = (~n & 1) | (n ^ 2) | (n << 1) | (n >> 1) | (n >>> 1);
          const cmp = [n < 1, n <= 2, n > 3, n >= 4, n == 5, n === 6, n != 7, n !== 8, !n];
          let opt = null;
          opt ??= api?.load ?? {};
          opt ||= {};
          opt &&= opt;
          const ok = a && b || !a;
          const re = /^\d+(?:\.\d+)?$/gi;
          console.log(typeof n, void 0, n instanceof Number, "x" in api, arguments.length, re, bits, cmp, ok);
          delete api.save;
          debugger;
          return true || false;
        }

        function loop(list) {
          label: for (let i = 0; i < list.length; i++) {
            if (i === 1) continue;
            if (i > 5) break label;
            else counter += i;
          }
          for (const key in list) {
            switch (key) {
              case "0":
                break;
              default:
                continue;
            }
          }
          do {
            counter++;
          } while (counter < 3);
          while (false) {}
          try {
            with (Math) {
              counter = max(counter, PI);
            }
          } catch (error) {
            throw error;
          } finally {
            counter = 0;
          }
        }

        export function CartView({ cart, onCheckout }) {
          const [open, setOpen] = useLocalState(false);
          document.title = `${cart.size} items`;
          return (
            <section className="cart">
              <Header title="Cart" />
              <ul>
                {cart.items.map((item) => (
                  <li key={item.id}>{format(item.price)}</li>
                ))}
              </ul>
              <button disabled={!open} onClick={() => setOpen(!open)}>
                Checkout
              </button>
              <img src={path.join("/img", "cart.png")} alt="" />
            </section>
          );
        }
        """#

    private static let typescript = #"""
        #!/usr/bin/env -S npx tsx
        // Order repository with typed events.
        import { EventEmitter } from "node:events";
        import * as path from "node:path";
        import type { Readable } from "node:stream";
        import { createRequire } from "node:module";
        import defaults from "./defaults.json" with { type: "json" };

        const require = createRequire(import.meta.url);
        const legacy = require("./legacy.cjs");

        declare global {
          interface Window {
            orders?: OrderRepository;
          }
        }

        export const MAX_ORDERS = 100;
        let counter: number = 0;
        var DEBUG: boolean | undefined = undefined;

        export enum Status {
          Open = "open",
          Paid = "paid",
        }

        export type OrderId = string & { readonly brand: unique symbol };
        type Keys = keyof Order;

        export interface Order {
          readonly id: OrderId;
          status: Status;
          lines: Array<{ price: number; qty?: number }>;
        }

        interface Pricing {
          tax: number;
          rate: number;
        }

        namespace Pricing {
          export const TAX = 0.2;
        }

        abstract class Repository<T extends { id: string }> {
          protected abstract table: string;
          abstract find(id: string): Promise<T | null>;
        }

        /**
         * Stores orders in memory.
         * @template T The stored shape.
         */
        export class OrderRepository extends Repository<Order> implements Iterable<Order> {
          static #instances = 0;
          protected table = "orders";
          private readonly items = new Map<string, Order>();
          public events = new EventEmitter();

          constructor(private readonly clock: () => Date = () => new Date()) {
            super();
            if (!new.target) throw new TypeError("call with new");
            OrderRepository.#instances++;
          }

          get size(): number {
            return this.items.size;
          }

          set size(value: number) {
            void value;
          }

          override async find(id: string, fallback?: Order): Promise<Order | null> {
            return this.items.get(id) ?? fallback ?? null;
          }

          *[Symbol.iterator](): Iterator<Order> {
            for (const order of this.items.values()) yield order;
          }

          static create(): OrderRepository {
            return new OrderRepository();
          }
        }

        export function total(
          lines: Order["lines"],
          [first, second]: number[],
          { tax, rate: fee }: Pricing,
          ...rest: number[]
        ): number {
          return lines.reduce((sum, line) => sum + line.price * (line.qty ?? 1), 0) * (1 + tax) + fee;
        }

        const format = function formatPrice(value: number): string {
          return `${value.toFixed(2)} €\n`;
        };

        OrderRepository.prototype.toString = function () {
          return "OrderRepository";
        };

        const api = {
          load: async (id: string) => fetch(`/orders/${id}`),
          save(): null {
            return null;
          },
        };

        const config = { retries: 3, path: path.join("a", "b"), api } satisfies Record<string, unknown>;
        const stream = null as unknown as Readable;
        let handler: () => Promise<Response>;
        handler = async () => await fetch("/api");

        function stats(a: number, b: number): boolean {
          let n = a + b - a * b / 2 % 3 ** 2;
          n += 1;
          n -= 1;
          n *= 2;
          n /= 2;
          n %= 5;
          n **= 2;
          n <<= 1;
          n >>= 1;
          n >>>= 1;
          n &= 3;
          n |= 4;
          n ^= 1;
          n++;
          n--;
          const bits = (~n & 1) | (n ^ 2) | (n << 1) | (n >> 1) | (n >>> 1);
          const cmp = [n < 1, n <= 2, n > 3, n >= 4, n == 5, n === 6, n != 7, n !== 8, !n];
          let opt: object | null = null;
          opt ??= config?.path ?? {};
          opt ||= {};
          opt &&= opt;
          const ok = a && b || !a;
          const re = /^\d+(?:\.\d+)?$/gi;
          console.log(typeof n, void 0, n instanceof Number, "x" in config, arguments.length, re, bits, cmp, ok);
          delete (config as Partial<typeof config>).retries;
          debugger;
          return true || false;
        }

        function loop(list: string[]): void {
          label: for (let i = 0; i < list.length; i++) {
            if (i === 1) continue;
            if (i > 5) break label;
            else counter += i;
          }
          for (const key in list) {
            switch (key) {
              case "0":
                break;
              default:
                continue;
            }
          }
          do {
            counter++;
          } while (counter < 3);
          while (false) {}
          try {
            window.orders = OrderRepository.create();
            document.title = `${counter}`;
          } catch (error: unknown) {
            throw error;
          } finally {
            counter = 0;
          }
        }

        export default { defaults, legacy, stream, handler, DEBUG, format, total, stats, loop };
        """#

    private static let tsx = #"""
        #!/usr/bin/env -S npx tsx
        // Order repository with typed events and its view.
        import React, { useState } from "react";
        import { EventEmitter } from "node:events";
        import * as path from "node:path";
        import type { Readable } from "node:stream";
        import { createRequire } from "node:module";
        import defaults from "./defaults.json" with { type: "json" };

        const require = createRequire(import.meta.url);
        const legacy = require("./legacy.cjs");

        declare global {
          interface Window {
            orders?: OrderRepository;
          }
        }

        export const MAX_ORDERS = 100;
        let counter: number = 0;
        var DEBUG: boolean | undefined = undefined;

        export enum Status {
          Open = "open",
          Paid = "paid",
        }

        export type OrderId = string & { readonly brand: unique symbol };
        type Keys = keyof Order;

        export interface Order {
          readonly id: OrderId;
          status: Status;
          lines: Array<{ price: number; qty?: number }>;
        }

        interface Pricing {
          tax: number;
          rate: number;
        }

        namespace Pricing {
          export const TAX = 0.2;
        }

        abstract class Repository<T extends { id: string }> {
          protected abstract table: string;
          abstract find(id: string): Promise<T | null>;
        }

        /**
         * Stores orders in memory.
         * @template T The stored shape.
         */
        export class OrderRepository extends Repository<Order> implements Iterable<Order> {
          static #instances = 0;
          protected table = "orders";
          private readonly items = new Map<string, Order>();
          public events = new EventEmitter();

          constructor(private readonly clock: () => Date = () => new Date()) {
            super();
            if (!new.target) throw new TypeError("call with new");
            OrderRepository.#instances++;
          }

          get size(): number {
            return this.items.size;
          }

          set size(value: number) {
            void value;
          }

          override async find(id: string, fallback?: Order): Promise<Order | null> {
            return this.items.get(id) ?? fallback ?? null;
          }

          *[Symbol.iterator](): Iterator<Order> {
            for (const order of this.items.values()) yield order;
          }

          static create(): OrderRepository {
            return new OrderRepository();
          }
        }

        export function total(
          lines: Order["lines"],
          [first, second]: number[],
          { tax, rate: fee }: Pricing,
          ...rest: number[]
        ): number {
          return lines.reduce((sum, line) => sum + line.price * (line.qty ?? 1), 0) * (1 + tax) + fee;
        }

        const format = function formatPrice(value: number): string {
          return `${value.toFixed(2)} €\n`;
        };

        OrderRepository.prototype.toString = function () {
          return "OrderRepository";
        };

        const api = {
          load: async (id: string) => fetch(`/orders/${id}`),
          save(): null {
            return null;
          },
        };

        const config = { retries: 3, path: path.join("a", "b"), api } satisfies Record<string, unknown>;
        const stream = null as unknown as Readable;
        let handler: () => Promise<Response>;
        handler = async () => await fetch("/api");

        function stats(a: number, b: number): boolean {
          let n = a + b - a * b / 2 % 3 ** 2;
          n += 1;
          n -= 1;
          n *= 2;
          n /= 2;
          n %= 5;
          n **= 2;
          n <<= 1;
          n >>= 1;
          n >>>= 1;
          n &= 3;
          n |= 4;
          n ^= 1;
          n++;
          n--;
          const bits = (~n & 1) | (n ^ 2) | (n << 1) | (n >> 1) | (n >>> 1);
          const cmp = [n < 1, n <= 2, n > 3, n >= 4, n == 5, n === 6, n != 7, n !== 8, !n];
          let opt: object | null = null;
          opt ??= config?.path ?? {};
          opt ||= {};
          opt &&= opt;
          const ok = a && b || !a;
          const re = /^\d+(?:\.\d+)?$/gi;
          console.log(typeof n, void 0, n instanceof Number, "x" in config, arguments.length, re, bits, cmp, ok);
          delete (config as Partial<typeof config>).retries;
          debugger;
          return true || false;
        }

        function loop(list: string[]): void {
          label: for (let i = 0; i < list.length; i++) {
            if (i === 1) continue;
            if (i > 5) break label;
            else counter += i;
          }
          for (const key in list) {
            switch (key) {
              case "0":
                break;
              default:
                continue;
            }
          }
          do {
            counter++;
          } while (counter < 3);
          while (false) {}
          try {
            window.orders = OrderRepository.create();
            document.title = `${counter}`;
          } catch (error: unknown) {
            throw error;
          } finally {
            counter = 0;
          }
        }

        export const helpers = { defaults, legacy, stream, handler, DEBUG, format, total, stats, loop };

        type CartProps = { repository: OrderRepository; onCheckout?: (id: OrderId) => void };

        export default function CartView({ repository, onCheckout }: CartProps): JSX.Element {
          const [open, setOpen] = useState<boolean>(false);
          const orders = [...repository];
          return (
            <section className="cart">
              <Header title="Orders" />
              <ul>
                {orders.map((order) => (
                  <li key={order.id} onClick={() => onCheckout?.(order.id)}>
                    {format(total(order.lines, [0, 0], { tax: Pricing.TAX, rate: 0 } as Pricing))}
                  </li>
                ))}
              </ul>
              <button disabled={!open} onClick={() => setOpen(!open)}>
                Checkout
              </button>
              <img src={path.join("/img", "cart.png")} alt="" />
            </section>
          );
        }
        """#

    private static let go = #"""
        // Package store keeps orders in memory.
        package store

        import (
        	"context"
        	"errors"
        	"fmt"
        )

        const (
        	MaxItems = 1 << 10
        	Ratio    = 0.75
        	Imag     = 2i
        	first    = iota
        )

        var ErrMissing = errors.New("store: missing\n")

        type Item struct {
        	ID    int
        	Name  string `json:"name"`
        	Price float64
        }

        type Store interface {
        	Get(ctx context.Context, id int) (*Item, error)
        }

        type memory struct {
        	items map[int]*Item
        	ch    chan<- int
        }

        // Get returns the item with the id.
        func (m *memory) Get(ctx context.Context, id int) (*Item, error) {
        	if item, ok := m.items[id]; ok && item != nil {
        		return item, nil
        	}
        	return nil, fmt.Errorf("get %d: %w", id, ErrMissing)
        }

        func Sum[T ~int | ~float64](values ...T) T {
        	var total T
        	for _, v := range values {
        		total += v
        	}
        	return total
        }

        func run(ctx context.Context, m *memory) {
        	n := len(m.items)
        	n++
        	n--
        	n -= 1
        	n *= 2
        	n /= 2
        	n %= 3
        	n &= 7
        	n |= 8
        	n ^= 1
        	n <<= 1
        	n >>= 1
        	flags := ^n&3 | n>>2 ^ n<<1 + n%2 - n/3*2
        	ready := !(n == 0) || n != 1 && n < 2 || n <= 3 || n > 4 || n >= 5
        	r := 'x'
        	raw := `C:\path`
        	items := make([]int, 0, MaxItems)
        	items = append(items, cap(items))
        	done := make(chan struct{})
        	go func() {
        		defer close(done)
        		done <- struct{}{}
        	}()
        	select {
        	case <-done:
        	case <-ctx.Done():
        		return
        	default:
        	}
        	switch {
        	case ready:
        		fallthrough
        	case flags > 0:
        		break
        	default:
        		goto end
        	}
        	for i := 0; i < 3; i++ {
        		if i == 1 {
        			continue
        		}
        	}
        end:
        	if v := Sum(1.5, 2.5); v > 0 {
        		fmt.Println(r, raw, v, true, false)
        	} else {
        		panic("unreachable")
        	}
        	_ = &m
        	var x interface{} = items
        	_ = x.([]int)
        }
        """#

    private static let rust = ##"""
        //! A tiny ledger: accounts, transfers and a C entry point.
        #![feature(gen_blocks, min_specialization)]

        extern crate alloc;

        mod storage;

        use std::collections::{self, HashMap};
        use std::fmt::{self, Display};
        use self::storage::Backend;
        use self::{storage::Memory};
        use std::convert::identity;
        use std::mem;
        use super::config;

        pub const MAX_ACCOUNTS: usize = 1_024;
        static GREETING: &str = "ledger\n";

        /// One account in the ledger.
        #[derive(Debug, Clone, PartialEq)]
        pub struct Account<'a> {
            pub name: &'a str,
            balance: i64,
        }

        pub enum Event {
            Opened { id: u32 },
            Moved(u32, u32, i64),
            Closed,
        }

        #[repr(C)]
        union Bits {
            int: u32,
            float: f32,
        }

        /** Moves money between accounts. */
        pub trait Ledger {
            type Error: Display;
            fn transfer(&mut self, from: u32, to: u32, amount: i64) -> Result<(), Self::Error>;
        }

        trait Describe {
            fn describe(&self) -> String;
        }

        impl<T: fmt::Debug> Describe for T {
            default fn describe(&self) -> String {
                format!("{self:?}")
            }
        }

        impl<'a> Account<'a> {
            pub fn new(name: &'a str) -> Self {
                Self { name, balance: 0 }
            }

            pub async fn sync<B>(&self, backend: &B) -> bool
            where
                B: Backend + ?Sized,
            {
                backend.save(self.name).await.is_ok()
            }
        }

        impl Display for Account<'_> {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                write!(f, "{}: {}", self.name, self.balance)
            }
        }

        macro_rules! debit {
            ($account:expr, $amount:expr) => {
                $account.balance -= $amount
            };
        }

        /* Exported for the C side. */
        #[no_mangle]
        pub extern "C" fn ledger_bits(value: u32) -> f32 {
            let bits = Bits { int: value };
            unsafe { bits.float }
        }

        fn evens() -> impl Iterator<Item = u32> {
            gen {
                for n in 0..10 {
                    yield n * 2;
                }
            }
        }

        fn run(accounts: &mut Vec<Account<'static>>, events: &[Event]) -> Option<i64> {
            let mut total = 0i64;
            let ratio = 0.5_f64 as i64;
            let letter = 'x';
            let raw = r#"C:\path"#;
            let ptr = &raw const total;
            let boxed: Box<dyn Fn(i64) -> i64> = Box::new(move |x| x + ratio);
            let map = HashMap::<String, i64>::new();
            let parsed = "42".parse::<i64>().ok()?;
            let width = mem::size_of::<u64>() + identity::<usize>(8);
            let _set: collections::BTreeSet<u8> = Default::default();
            for event in events {
                match event {
                    crate::Event::Opened { id } if *id > 0 => continue,
                    Event::Moved(_, _, amount) => total += amount,
                    Event::Closed => break,
                    _ => {}
                }
            }
            'outer: loop {
                while let Some(ref account) = accounts.first() {
                    if account.balance < 0 {
                        break 'outer;
                    } else {
                        debit!(accounts[0], 1);
                    }
                }
                return None;
            }
            println!("{} {} {:?} {} {} {}", GREETING, letter, ptr, raw, boxed(1), map.len());
            let _ = (true, false, MAX_ACCOUNTS, evens().count(), parsed, width, Memory::default());
            Some(total * 2)
        }
        """##

    private static let php = #"""
        <?php

        declare(strict_types=1);

        namespace App\Billing;

        use App\Models\Customer;
        use App\Models\Invoice as Bill;
        use function App\Support\format_money;
        use const App\Support\DEFAULT_CURRENCY;
        use App\Support\{Clock, function now, const MAX_RETRIES};

        require_once __DIR__ . '/bootstrap.php';
        include 'helpers.php';
        include_once 'legacy.php';
        require 'config.php';

        /**
         * Charges customers and keeps the ledger in sync.
         *
         * @param Customer $customer The customer to charge.
         * @return Bill|null The invoice, or null when nothing is due.
         * @throws \RuntimeException When the gateway is down.
         */
        #[Service(name: 'billing'), \Attribute]
        final class BillingService extends BaseService implements Chargeable, \Countable
        {
            use LogsActivity, Retries {
                Retries::attempt insteadof LogsActivity;
                LogsActivity::attempt as protected logAttempt;
            }

            public const int MAX_ATTEMPTS = 3;
            private const string LEDGER = 'main';

            private static ?self $instance = null;
            protected readonly array $rates;
            public int|float $total = 0.0;

            public function __construct(
                private readonly Gateway $gateway,
                protected ?\DateTimeInterface $clock = null,
            ) {
                parent::__construct();
                $this->rates = array('EUR' => 1.0, 'USD' => 1.08);
            }

            public static function instance(): static
            {
                return static::$instance ??= new static(new namespace\Gateway());
            }

            public function charge(Customer $customer, int $cents = 0): ?Bill
            {
                static $calls = 0;
                global $logger;
                $calls++;

                if ($cents <= 0 and !$customer->isActive() or $customer instanceof Guest xor false) {
                    return null;
                } elseif ($cents > self::MAX_ATTEMPTS * 1_000) {
                    throw new \RuntimeException("Too much: {$cents} for {$customer->name}\n");
                } else {
                    $amount = (float) $cents / 100;
                }

                $bill = new Bill($customer, $amount);
                $copy = clone $bill;
                $__total = $this->total + $amount;
                $field = 'total';
                $this->$field = $__total;
                $name = 'calls';
                $$name = 1;

                try {
                    $this->gateway->send($bill, retries: MAX_RETRIES);
                } catch (GatewayError | \TypeError $error) {
                    $logger?->warning($error->getMessage());
                } finally {
                    Customer::touch($customer);
                    \App\Models\Customer::flush();
                    namespace\Ledger::record(self::LEDGER, $copy);
                }

                return $bill;
            }

            public function status(Bill $bill): string
            {
                return match (true) {
                    $bill->paid => 'paid',
                    $bill->due < now() => 'overdue',
                    default => 'open',
                };
            }

            protected function audit(): void
            {
            }

            public function lines(): \Generator
            {
                yield 1;
                yield from [2, 3];
            }

            public function count(): int
            {
                [$first, $second] = [1, 2];
                list($a, $b) = [$first, $second];
                $sum = array_sum(array_map(fn(int $x): int => $x * 2, [$a, $b]));
                $hex = 0x1F + 0b101 + 0o17 + 1.5e3 + PHP_INT_MAX;
                $label = __CLASS__ . __FUNCTION__ . __LINE__;

                for ($i = 0; $i < 3; $i++) {
                    if ($i === 1) {
                        continue;
                    }
                    break;
                }
                foreach ($this->rates as $code => $rate) {
                    print $code . $rate;
                }
                while (false) {
                }
                do {
                    $sum--;
                } while ($sum > 10);
                switch ($sum) {
                    case 1:
                        echo 'one';
                        break;
                    default:
                        echo 'many';
                }
                goto done;
                done:
                return $sum;
            }
        }

        abstract class BaseService
        {
            abstract protected function audit(): void;
        }

        interface Chargeable
        {
            public function charge(Customer $customer, int $cents = 0): ?Bill;
        }

        trait Retries
        {
            public function attempt(callable $fn): mixed
            {
                return $fn();
            }
        }

        enum Status: string
        {
            case Paid = 'paid';
            case Open = 'open';

            public function label(): string
            {
                return ucfirst($this->value);
            }
        }

        function format_total(int|float $value, string ...$parts): string
        {
            $html = <<<HTML
                <p class="total">{$value} {$parts[0]}</p>
                HTML;
            $raw = <<<'TEXT'
                Raw $value stays as is
                TEXT;
            $double = "Total: $value\t" . 'single' . `ls -la`;
            $nothing = null;
            $flag = true || FALSE;
            $amount = (int) '42' + (string) 1 . (bool) 0;

            if (is_null($nothing)) {
                exit(1);
            }

            return $html . $raw . $double;
        }

        $items = ['a' => 1, 'b' => 2];
        ?>
        <!doctype html>
        <ul>
        <?php foreach ($items as $key => $value): ?>
            <li><?= htmlspecialchars($key) ?>: <?= $value ?></li>
        <?php endforeach; ?>
        </ul>
        <?php if ($items): ?>
            <p>Some</p>
        <?php elseif (empty($items)): ?>
            <p>None</p>
        <?php else: ?>
            <p>Odd</p>
        <?php endif; ?>
        <?php for ($i = 0; $i < 2; $i++): ?>
            <b><?= $i ?></b>
        <?php endfor; ?>
        <?php while (false): ?>
        <?php endwhile; ?>
        <?php switch ($items): ?>
        <?php case 1: ?>
        <?php endswitch; ?>
        <?php declare(ticks=1): ?>
        <?php enddeclare; ?>
        """#

    private static let ruby = #"""
        #!/usr/bin/env ruby
        # frozen_string_literal: true

        require "json"
        require_relative "support/money"

        # Keeps a list of orders and prints a report.
        module Shop
          VERSION = "1.2.0"
          DEFAULT_TAGS = %w(new sale gift).freeze
          STATES = %i(open paid).freeze

          class Error < StandardError
            def initialize(message = "shop error")
              super
            end
          end

          class Order
            attr_reader :id, :lines
            @@count = 0

            def initialize(id, lines = [], *extra, currency: "EUR", **options, &block)
              @id = id
              @lines = lines
              @currency = currency
              @@count += 1
              block&.call(self)
            end

            def self.create(attrs)
              new(attrs[:id], attrs.fetch(:lines, []))
            end

            def name=(value)
              @name = value
            end

            alias title name=

            def total
              @lines.sum { |line| line[:price] * line.fetch(:qty, 1) }
            end

            def strict(**nil); end

            def each_line((first, second), tax:)
              return enum_for(:each_line) unless block_given?

              @lines.each_with_index do |line, index|
                next if line.nil?
                yield line, index, first, second, tax
              end
            end

            def to_s
              "Order ##{@id}: #{total}\n"
            end

            private

            def audit
              defined?(@name) ? @name : :"no name"
            end
          end

          def self.report(orders)
            attempts = 0
            begin
              orders.each do |order|
                case order.total
                when 0 then puts "empty"
                when 1..100 then puts "small"
                else puts "large"
                end
              end
            rescue IOError => error
              attempts += 1
              retry if attempts < 3 && !error.nil? || false
            ensure
              puts "done"
            end
          end

          def self.parse(input)
            case JSON.parse(input, symbolize_names: true)
            in { id: Integer => id, state: "paid" }
              Order.new(id)
            in [first, *]
              parse(first.to_json)
            end
          end

          def self.misc
            for i in [1, 2.5, 0x1F] do
              break if i > 2
            end
            i = 0
            while i < 3
              i += 1
            end
            until i.zero?
              i -= 1
            end
            if i == 0 and true
              log = `git log -1 --oneline`
            elsif i > 0 or nil
              log = nil
            end
            square = ->(x) { x * x }
            text = <<~TEXT
              Version #{VERSION} at #{__FILE__}:#{__LINE__} (#{__ENCODING__})
            TEXT
            pattern = /\A[a-z]+\d*\z/i
            { square: square.call(2), text: text, log: log, pattern: pattern, "key" => 'single\n' }
          end
        end

        puts Shop::Order.create(id: 1).to_s if __FILE__ == $PROGRAM_NAME
        """#

    private static let java = #"""
        /*
         * Order service: records, sealed results and a small worker.
         */
        package com.example.shop;

        import java.util.List;
        import java.util.Map;
        import java.util.concurrent.atomic.AtomicInteger;
        import static java.util.Objects.requireNonNull;

        /**
         * Places orders and reports their totals.
         *
         * @author Shop Team
         * @see Order
         */
        @Service("orders")
        public final class OrderService extends BaseService implements Runnable, AutoCloseable {
            public static final int MAX_ITEMS = 100;
            private static final double TAX = 0.2d;
            private transient volatile boolean running;
            protected final AtomicInteger counter = new AtomicInteger();
            private final Map<String, List<Order>> byCustomer;

            public OrderService(Map<String, List<Order>> byCustomer) {
                super();
                this.byCustomer = requireNonNull(byCustomer);
            }

            /**
             * Sums the order lines.
             *
             * @param order the order to sum
             * @return the total with tax
             * @throws IllegalStateException when the service is stopped
             */
            @Override
            @Deprecated(since = "2.0")
            public strictfp double total(final Order order) throws IllegalStateException {
                if (!running) {
                    throw new IllegalStateException("stopped\n");
                } else if (order == null || order.lines().isEmpty() && MAX_ITEMS > 0) {
                    return 0.0;
                }
                double sum = 0;
                for (Line line : order.lines()) {
                    sum += line.price() * line.quantity();
                }
                return sum * (1 + TAX);
            }

            public synchronized void run() {
                running = true;
                int hex = 0x1F, octal = 017, plain = 42;
                long big = 1_000_000L;
                float ratio = 0x1.8p1f;
                char letter = 'x';
                byte small = (byte) (hex << 2 >> 1 >>> 1 & 3 | 4 ^ ~5);
                short tiny = (short) (hex % 3 - octal / 2);
                assert plain >= 0 && big <= Long.MAX_VALUE : "overflow";
                outer:
                for (int i = 0; i < MAX_ITEMS; i++) {
                    if (i == 1) {
                        continue;
                    }
                    while (i != 0) {
                        break outer;
                    }
                }
                do {
                    counter.incrementAndGet();
                } while (counter.get() < 3);
                Object shape = new Circle(2);
                if (shape instanceof Circle c) {
                    System.out.println(c.radius() + " " + letter + small + tiny + ratio);
                }
                String size = switch (plain) {
                    case 1, 2 -> "small";
                    case 3 -> {
                        yield "medium";
                    }
                    default -> "large";
                };
                String kind = switch (shape) {
                    case Circle c when c.radius() > 1 -> "big circle";
                    case Circle c -> "circle";
                    default -> "other";
                };
                switch (size) {
                    case "small":
                        break;
                    default:
                        System.out.println(kind);
                }
                // Print each number as text.
                List.of(1, 2).stream().map(String::valueOf).forEach(System.out::println);
                Runnable task = () -> System.out.println(this);
                task.run();
            }

            @Override
            public void close() {
                try {
                    running = false;
                } catch (RuntimeException e) {
                    e.printStackTrace();
                } finally {
                    counter.set(0);
                }
            }

            private native long nativeHandle();
        }

        abstract class BaseService {
            protected abstract void close() throws Exception;
        }

        record Line(String name, double price, int quantity) {
        }

        record Order(String id, List<Line> lines) {
        }

        sealed interface Shape permits Circle, Square {
        }

        record Circle(double radius) implements Shape {
        }

        non-sealed class Square implements Shape {
        }

        enum Status {
            OPEN,
            PAID;

            boolean isDone() {
                return this == PAID ? true : false;
            }
        }

        @interface Service {
            String value() default "";
        }

        // The module descriptor, as in module-info.java.
        open module com.example.shop {
            requires transitive java.logging;
            exports com.example.shop to com.example.app;
            opens com.example.shop.internal;
            uses com.example.shop.spi.Gateway;
            provides com.example.shop.spi.Gateway with com.example.shop.StripeGateway;
        }
        """#

    private static let kotlin = #"""
        #!/usr/bin/env kotlin
        @file:JvmName("Orders")
        @file:JvmMultifileClass

        package com.example.shop

        import kotlinx.coroutines.delay
        import java.time.Instant as Moment

        /**
         * One line of an order.
         */
        data class Line(val name: String, val price: Double, var quantity: Int = 1)

        enum class Status {
            OPEN, PAID;

            fun isDone() = this == PAID
        }

        sealed interface Result<out T> {
            data class Ok<T>(val value: T) : Result<T>
            object Missing : Result<Nothing>
        }

        typealias Lines = MutableList<Line>

        annotation class Audited(val reason: String)

        // Keeps orders in memory.
        @Audited("billing")
        open class Repository<in K : Comparable<K>>(private val name: String) : AutoCloseable {
            private val items = mutableMapOf<Any, Lines>()
            lateinit var owner: String
            @field:Transient private var cache: Any? = null
            var size: Int = 0
                get() = field
                private set(value) {
                    field = value
                }

            init {
                require(name.isNotEmpty()) { "name is empty" }
            }

            constructor() : this("default")

            @Throws(IllegalStateException::class)
            open suspend fun load(key: K): Result<Lines> {
                delay(10L)
                val lines = items[key] ?: return Result.Missing
                return Result.Ok(lines)
            }

            inline fun <reified T> first(): T? = items.values.firstOrNull() as? T

            override fun close() {
                items.clear()
                super.toString()
            }

            companion object {
                const val MAX_ITEMS = 0x7F
                private const val MASK = 0b1

                @JvmStatic
                fun create(): Repository<String> = Repository("orders")
            }
        }

        infix fun Int.times(line: Line): Double = this * line.price

        fun total(vararg lines: Line, tax: Double = 0.2): Double {
            var sum = 0.0
            for (line in lines) {
                sum += line.quantity times line
            }
            return sum * (1 + tax)
        }

        fun report(repository: Repository<String>, status: Status?, raw: Any): String {
            var n = 42
            n += 1
            n -= 1
            n *= 2
            n /= 2
            n %= 3
            n++
            n--
            val big = 1_000L + 7u.toLong() + 2.5e3.toLong()
            val flags = listOf(n > 1, n >= 2, n < 3, n <= 4, n == 5, n != 6, !(n % 2 == 0) && true || false)
            val same = raw === repository || raw !== status
            val letter = 'x'
            val name = status?.name ?: "none"
            val forced = status!!.ordinal
            val text = raw as String
            val check = raw is Int || raw !is Long
            val inRange = n in 1..10 && n !in 20..30
            val label = when (status) {
                Status.OPEN -> "open"
                Status.PAID -> "paid"
                null -> "unknown"
            }
            val digits = "\\d+".toRegex()
            val words = Regex("[a-z]+")
            val literal = Regex.fromLiteral("a.b")
            val squares = arrayOf(1, 2, 3).map { it * it }.filter { square -> (square - 1) / 2 > 0 }
            val newline = '\n'
            val pairs = mapOf(1 to "a").mapValues { (key, value) -> "$key=$value" }
            loop@ for (i in 0 until 3) {
                if (i == 1) continue@loop else break@loop
            }
            do {
                n -= 1
            } while (n > 0)
            try {
                if (big < 0) throw IllegalArgumentException("negative\n")
            } catch (e: IllegalArgumentException) {
                println(e.message)
            } finally {
                println("done")
            }
            val moment = Moment.now()
            val print = ::println
            print(listOf(newline, flags, same, letter, name, forced, text, check, inRange))
            print(listOf(digits, words, literal, squares, pairs))
            return "$label ${big + n} ${repository.size} $moment"
        }

        actual fun platformName(): String = "JVM"
        """#

    private static let c = #"""
        /* Ring buffer of samples with a tiny CLI. */
        #include <stdio.h>
        #include <stdlib.h>
        #include "ring.h"

        #ifndef RING_CAPACITY
        #define RING_CAPACITY 64
        #endif

        #ifdef DEBUG
        #define LOG(fmt, ...) fprintf(stderr, fmt "\n", __VA_ARGS__)
        #elif defined(TRACE)
        #define LOG(fmt, ...) ((void)0)
        #else
        #define LOG(fmt, ...)
        #endif

        #if RING_CAPACITY > 128
        #error "capacity too large"
        #endif

        #pragma once

        typedef enum { RING_OK, RING_FULL, RING_EMPTY } ring_status;

        typedef union {
            unsigned int bits;
            float value;
        } sample;

        struct ring {
            sample items[RING_CAPACITY];
            size_t head, tail;
            volatile long count;
            void (*on_full)(struct ring *);
        };

        extern int verbose;
        static const char *NAMES[] = {"ok", "full", "empty"};

        static inline int ring_is_full(const struct ring *r) {
            return r->count == RING_CAPACITY;
        }

        ring_status ring_push(struct ring *r, float value) {
            if (r == NULL || ring_is_full(r)) {
                if (r != NULL && r->on_full) {
                    r->on_full(r);
                } else {
                    return RING_EMPTY;
                }
                return RING_FULL;
            }
            r->items[r->tail].value = value;
            r->tail = (r->tail + 1) % RING_CAPACITY;
            r->count++;
            return RING_OK;
        }

        int main(int argc, char **argv) {
            struct ring *r = calloc(1, sizeof(struct ring));
            unsigned long total = 0;
            char separator = '\t';
            double ratio = 0.5e-3;
            int i = 0;

            for (i = 1; i < argc && i != 10; i++) {
                if (argv[i][0] == '-' || i > 5) {
                    continue;
                }
                total += (unsigned long)atoi(argv[i]);
                ring_push(r, (float)total * ratio);
            }
            while (r->count > 0) {
                r->count--;
                total -= 1;
            }
            do {
                i = i - 1;
            } while (i > 0);
            switch (ring_push(r, 1.0f)) {
            case RING_OK:
                break;
            default:
                goto fail;
            }
            printf("%lu%c%s\n", total, separator, NAMES[RING_OK]);
            LOG("count %ld", r->count);
            free(r);
            return 0;
        fail:
            free(&*r);
            return 1;
        }
        """#

    private static let cpp = #"""
        // Order book: a templated container, a coroutine and a small main.
        #pragma once

        #include <coroutine>
        #include <iostream>
        #include <map>
        #include <string>
        #include "book.hpp"

        #ifndef BOOK_DEPTH
        #define BOOK_DEPTH 10
        #endif

        #define SQUARE(x) ((x) * (x))

        #ifdef _WIN32
        #define PLATFORM "windows"
        #elif defined(__APPLE__)
        #define PLATFORM "macos"
        #else
        #define PLATFORM "linux"
        #endif

        #if __cplusplus < 202002L
        #error "C++20 required"
        #endif

        namespace Market::Detail {

        template <typename T>
        concept Priced = requires(T t) {
            { t.price() } -> std::convertible_to<double>;
        };

        struct Order {
            std::string id;
            double amount = 0.0;
            double price() const noexcept { return amount; }
        };

        enum class Side : unsigned char { Buy, Sell };

        union Tick {
            int raw;
            float value;
        };

        class Book final : public Base {
        public:
            explicit Book(std::string name) : name_(std::move(name)) {}
            Book(const Book &) = delete;
            ~Book() override = default;

            template <Priced T>
            void add(const T &order);

            friend std::ostream &operator<<(std::ostream &out, const Book &book);

            virtual bool empty() const { return this->orders_.empty(); }

        protected:
            static constexpr int depth = BOOK_DEPTH;

        private:
            mutable int reads_ = 0;
            std::string name_;
            std::map<std::string, Order> orders_;
        };

        template <Priced T>
        void Book::add(const T &order) {
            orders_.emplace(order.id, order);
        }

        consteval int twice(int n) { return n * 2; }
        constinit static int counter = 0;
        extern volatile int ticks;

        Task<int> fetch(Book &book) {
            co_await std::suspend_never{};
            co_yield book.empty() ? 0 : 1;
            co_return twice(3);
        }

        }  // namespace Market::Detail

        using Market::Detail::Book;

        inline auto total(const std::map<std::string, double> &prices) -> double {
            auto sum = 0.0;
            for (const auto &[name, price] : prices) {
                if (price < 0 || name.empty()) {
                    continue;
                } else if (price > 1e6 && !name.empty()) {
                    break;
                }
                sum += price;
            }
            return sum;
        }

        int main(int argc, char *argv[]) {
            Book *book = new Book("main");
            auto raw = R"(C:\orders\today)";
            char letter = 'x';
            int n = sizeof(Book) + SQUARE(argc);
            n -= 1;
            n++;
            n--;
            try {
                book->add<Market::Detail::Order>({"a", 1.5});
                auto copy = std::make_unique<Book>("copy");
                if (copy == nullptr) {
                    throw std::runtime_error("no memory\n");
                }
            } catch (const std::exception &error) {
                std::cerr << error.what() << letter << raw << '\n';
            }
            switch (n) {
            case 0:
                goto done;
            default:
                do {
                    n = n - 1;
                } while (n > 0 && n != 5);
            }
            typedef unsigned long size;
            size width = static_cast<size>(n);
        done:
            delete book;
            std::cout << PLATFORM << '\n';
            return width == 0 ? 0 : 1;
        }
        """#

    private static let csharp = #"""
        extern alias Legacy;

        global using System.Text;
        using System;
        using System.Collections.Generic;
        using System.Linq;
        using System.Threading.Tasks;
        using Json = System.Text.Json.JsonSerializer;

        namespace Shop
        {
            /// <summary>Raised when an order changes.</summary>
            public delegate void OrderChanged(Order order);

            public interface IRepository<T> where T : class, notnull
            {
                Task<T?> FindAsync(string id);
            }

            public enum Status
            {
                Open,
                Paid = 2,
            }

            public record Line(string Name, decimal Price, int Quantity = 1);

            public readonly struct Money
            {
                public decimal Amount { get; init; }
                public static implicit operator decimal(Money money) => money.Amount;
                public static explicit operator Money(decimal value) => new() { Amount = value };
                public static Money operator +(Money a, Money b) => (Money)(a.Amount + b.Amount);
            }

            [Serializable]
            public sealed class Order : EntityBase, IComparable<Order>
            {
                private readonly List<Line> lines = new();
                private event OrderChanged? changed;
                private static readonly object Gate = new();

                public event OrderChanged Changed
                {
                    add { changed += value; }
                    remove { changed -= value; }
                }

                public string Id { get; private set; } = "";
                public Status Status { get; set; }

                public Order(string id) : base(id)
                {
                    Id = id ?? throw new ArgumentNullException(nameof(id));
                }

                ~Order()
                {
                    lines.Clear();
                }

                public int CompareTo(Order? other) => string.Compare(Id, other?.Id, StringComparison.Ordinal);

                [Obsolete("Use TotalAsync")]
                public decimal Total(params Line[] extra)
                {
                    decimal sum = 0m;
                    foreach (var line in lines.Concat(extra))
                    {
                        sum += line.Price * line.Quantity;
                    }
                    return sum;
                }

                public async Task<decimal> TotalAsync(bool includeTax = true)
                {
                    await Task.Delay(10);
                    return includeTax ? Total() * 1.2m : Total();
                }

                public IEnumerable<string> Names()
                {
                    foreach (var line in lines)
                    {
                        if (line.Quantity == 0) continue;
                        yield return line.Name;
                    }
                    yield break;
                }

                public unsafe void Stats(ref int count, out double ratio, in int limit)
                {
                    int n = 42, m = 0x1F;
                    n += 1;
                    n -= 1;
                    n *= 2;
                    n /= 2;
                    n %= 3;
                    n &= 7;
                    n |= 8;
                    n ^= 1;
                    n <<= 1;
                    n >>= 1;
                    n >>>= 1;
                    n++;
                    n--;
                    n = n - 1 / 2;
                    var bits = (~n & 1) | (n ^ 2) | (n << 1) | (n >> 1) | (n >>> 1);
                    var flags = new[] { n < 1, n <= 2, n > 3, n >= 4, n == 5, n != 6, !(n % 2 == 0) && true || false };
                    string? label = null;
                    label ??= "none";
                    var size = sizeof(int) + m;
                    Span<int> buffer = stackalloc int[4];
                    var slice = buffer[1..3];
                    int big = checked(n * 1000);
                    int wrapped = unchecked(n * 1000);
                    char letter = 'x';
                    var type = typeof(Order);
                    var verbatim = @"C:\orders";
                    var text = $"Order {Id}: {Total():F2}\n";
                    var raw = """
                        {"id": 1}
                        """;
                    var json = $"""
                        {"id": {{n}}}
                        """;
                    var copy = new Line("a", 1m) with { Quantity = 2 };
                    var expensive =
                        from line in lines
                        let price = line.Price * line.Quantity
                        where price > 100
                        select line.Name;
                    object shape = copy;
                    if (shape is Line { Quantity: > 1 } found && shape as Line != null)
                    {
                        Console.WriteLine(found);
                    }
                    var kind = shape switch
                    {
                        Line l when l.Price > 10 => "big",
                        Line => "line",
                        _ => "other",
                    };
                    lock (Gate)
                    {
                        count = bits + size + slice.Length + big + wrapped;
                    }
                    ratio = 0.5;
                    for (var i = 0; i < limit; i++)
                    {
                        if (i == 3) goto done;
                        else if (int.TryParse(label, out var parsed)) Stats(ref parsed, out var _, limit);
                        else continue;
                    }
                    do
                    {
                        n--;
                    } while (n > 0);
                    try
                    {
                        switch (Status)
                        {
                            case Status.Open:
                                break;
                            default:
                                throw new InvalidOperationException();
                        }
                    }
                    catch (InvalidOperationException e) when (e.Message.Length > 0)
                    {
                        Console.WriteLine(e);
                    }
                    finally
                    {
                        changed?.Invoke(this);
                    }
                done:
                    Console.WriteLine($"{letter}{type}{verbatim}{text}{raw}{json}");
                    Console.WriteLine($"{expensive}{flags}{label}{kind}{global::System.Environment.NewLine}");
                    int Local(int x) => x * 2;
                    Local(n);
                    while (false) { }
                }

                [DllImport("libc")]
                private static extern int getpid();
            }
        }
        """#

    private static let shell = #"""
        #!/usr/bin/env bash
        # Builds the release archive and uploads it.
        set -euo pipefail

        export RELEASE_DIR="${HOME}/releases"
        readonly VERSION=$(git describe --tags --always)
        targets=(arm64 x86_64)

        log() {
          echo "[$(date +%H:%M:%S)] $*" >&2
        }

        function build_target {
          local arch="$1"
          if [[ -z "$arch" ]]; then
            return 1
          elif [ "$arch" = "arm64" ] && true; then
            swift build -c release --arch "$arch" 2>&1 | tee "build-$arch.log"
          else
            log 'unknown arch' || exit 2
          fi
        }

        for arch in "${targets[@]}"; do
          build_target "$arch"
        done

        count=0
        while [ $count -lt 3 ]; do
          count=$((count + 1))
        done

        until test -d "$RELEASE_DIR"; do
          mkdir -p "$RELEASE_DIR"
        done

        case "${1:-build}" in
          build | all)
            log "building ${VERSION}"
            ;;
          clean)
            rm -rf .build
            ;;
          *)
            log "usage: $0 [build|clean]"
            ;;
        esac

        select choice in upload skip; do
          break
        done

        diff <(ls "$RELEASE_DIR") <(ls dist) > changes.txt
        cat >> notes.md <<EOF_NOTES
        Release ${VERSION} for ${#targets[@]} targets
        EOF_NOTES
        sort < changes.txt
        unset count choice
        """#

    private static let dockerfile = #"""
        # syntax=docker/dockerfile:1.7
        ARG SWIFT_VERSION=6.2
        FROM swift:${SWIFT_VERSION}@sha256:4a5b6c7d8e9f00112233445566778899aabbccddeeff00112233445566778899 AS build
        MAINTAINER Shop Team <dev@example.com>
        LABEL org.opencontainers.image.title="shop" version='1.0'
        WORKDIR /src
        COPY --chown=1000:1000 Package.swift Package.resolved ./
        ADD https://example.com/certs.tar.gz /tmp/
        RUN swift package resolve && \
            swift build -c release --static-swift-stdlib
        RUN <<EOF
        set -e
        echo "built $SWIFT_VERSION" > /build.txt
        EOF

        FROM ubuntu:24.04
        ENV APP_HOME=/app PORT=8080
        COPY --from=build /src/.build/release/shop ${APP_HOME}/shop
        VOLUME ["/data"]
        EXPOSE 8080/tcp
        USER 1000:1000
        SHELL ["/bin/bash", "-o", "pipefail", "-c"]
        ONBUILD RUN echo "extending shop"
        STOPSIGNAL SIGTERM
        HEALTHCHECK --interval=30s CMD curl -f "http://localhost:${PORT}/health" || exit 1
        ENTRYPOINT ["/app/shop"]
        CMD ["serve", "--port", "8080"]

        """#

    private static let make = #"""
        # Builds the shop binary, its docs and a release archive.
        include config.mk
        -include local.mk
        sinclude extra.mk

        CC := clang
        CFLAGS ?= -O2 -Wall
        LDFLAGS += -lm
        PREFIX ::= /usr/local
        GIT_SHA != git rev-parse --short HEAD
        VERSION = 1.0
        override DEBUG = 0
        private TMPDIR = /tmp/shop
        export PATH
        unexport MAKEFLAGS
        undefine LEGACY
        VPATH = src
        vpath %.h include
        .RECIPEPREFIX =

        SOURCES := $(wildcard src/*.c)
        OBJECTS := $(patsubst src/%.c,build/%.o,$(SOURCES))
        HEADERS := $(sort $(dir $(SOURCES)) $(notdir $(SOURCES)))
        NAMES := $(basename $(notdir $(SOURCES))) $(suffix $(firstword $(SOURCES)))
        FLAGS := $(strip $(subst -O2,-O3,$(CFLAGS))) $(findstring clang,$(CC))
        TESTS := $(filter %_test.c,$(SOURCES)) $(filter-out %_test.c,$(SOURCES))
        LIBS := $(addprefix -l,m pthread) $(addsuffix .a,core) $(join a b,1 2)
        COUNT := $(words $(SOURCES)) $(word 1,$(SOURCES)) $(wordlist 1,2,$(SOURCES)) $(lastword $(SOURCES))
        ROOT := $(realpath .) $(abspath build) ${PREFIX}
        UPPER = $(shell echo '$(1)' | tr a-z A-Z)
        SHOUT := $(call UPPER,shop)
        LIST := $(foreach f,$(SOURCES),"$(f)")
        MODE := $(if $(DEBUG),debug,release) $(or $(CC),cc) $(and $(CC),$(LD))
        ORIGIN := $(value CC) $(file < VERSION)

        define BANNER
        Shop $(VERSION) ($(GIT_SHA))
        endef

        $(eval $(call UPPER,init))

        ifeq ($(DEBUG),1)
        CFLAGS += -g
        else ifneq ($(CC),gcc)
        CFLAGS += -fcolor-diagnostics
        endif

        ifeq "$(CC)" 'clang'
        CFLAGS += -Weverything
        endif

        ifdef VERBOSE
        $(info building $(VERSION))
        endif
        ifndef PREFIX
        $(error PREFIX is not set)
        endif

        .PHONY: all clean install
        .DELETE_ON_ERROR:

        all: build/shop docs

        build/shop: $(OBJECTS) | build
        	$(CC) $(LDFLAGS) -o $@ $^ $(LIBS)
        	@echo "linked $@ from $+"

        build/%.o: src/%.c $(HEADERS)
        	-@mkdir -p $(@D)
        	+$(CC) $(CFLAGS) -c $< -o $@ ; echo $(@F) $? $* $%

        docs/a.html docs/b.html &: docs/source.md
        	pandoc $< -o docs/a.html; cp docs/a.html docs/b.html

        version: ; @echo $(VERSION)

        build:
        	mkdir -p $@

        install:: all
        	install -m 755 build/shop $(PREFIX)/bin/shop

        clean:
        	$(RM) -r build
        	$(warning cleaned $$HOME)
        	echo 'done'

        """#

    private static let lua = #"""
        #!/usr/bin/env lua
        -- Inventory module: items, totals and a small report.
        local json = require("json")
        local MAX_ITEMS <const> = 100
        local log <close> = setmetatable({}, { __close = function() print("closed") end })

        global VERSION = "1.2"

        local Inventory = {}
        Inventory.__index = Inventory

        --[[ Creates an empty inventory. ]]
        function Inventory.new(name)
          local self = setmetatable({ name = name, items = {}, ["count"] = 0 }, Inventory)
          return self
        end

        function Inventory:add(item, quantity)
          quantity = quantity or 1
          if not item or quantity <= 0 then
            error("bad item\n")
          elseif #self.items >= MAX_ITEMS then
            return false
          else
            self.items[#self.items + 1] = { item = item, quantity = quantity }
          end
          self.count = self.count + quantity
          return true
        end

        local total = function(...)
          local sum = 0
          for _, value in ipairs({ ... }) do
            sum = sum + value * 2 - 1 / 3 % 4 ^ 2 // 1
          end
          return sum
        end

        local helpers = {
          shout = function(text) return text:upper() .. "!" end,
        }

        local function report(inventory)
          local lines = {}
          for i = 1, #inventory.items do
            local entry = inventory.items[i]
            lines[i] = string.format("%s x%d", entry.item, entry.quantity)
          end
          local flags = { 1 < 2, 2 > 1, 1 ~= 2, 1 == 1, 0x10 >= 1.5e2, ~5 & 3 | 4 ~ 1 << 2 >> 1 }
          local n = 0
          while n < 3 do
            n = n + 1
            if n == 2 then goto continue end
            ::continue::
          end
          repeat
            n = n - 1
          until n == 0
          do
            local ok, err = pcall(json.encode, lines)
            print(ok and err or nil, true, false, flags, [[long
        string]])
          end
          for key, value in pairs(inventory) do
            if type(value) == "function" then break end
          end
          return table.concat(lines, ";"), helpers.shout(inventory.name), total(1, 2, 3)
        end

        return { Inventory = Inventory, report = report };
        """#

    private static let sql = #"""
        -- Shop schema: customers, orders and reports.
        /* Runs on PostgreSQL 16. */
        BEGIN TRANSACTION;

        CREATE EXTENSION IF NOT EXISTS pgcrypto;
        CREATE SCHEMA IF NOT EXISTS shop AUTHORIZATION admin;

        CREATE TYPE shop.status AS ENUM ('open', 'paid', 'cancelled');

        CREATE TABLE IF NOT EXISTS shop.customers (
            id BIGSERIAL PRIMARY KEY,
            uuid UUID NOT NULL DEFAULT gen_random_uuid(),
            email VARCHAR(255) NOT NULL UNIQUE,
            name TEXT,
            balance NUMERIC(12, 2) DEFAULT 0.00 CHECK (balance >= 0),
            active BOOLEAN DEFAULT TRUE,
            tags JSONB,
            born DATE,
            created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP
        );

        CREATE TEMPORARY TABLE import_rows (line INT, payload TEXT);

        CREATE UNLOGGED TABLE shop.orders (
            id SERIAL PRIMARY KEY,
            customer_id BIGINT REFERENCES shop.customers (id) ON DELETE CASCADE,
            status shop.status DEFAULT 'open',
            total DECIMAL(10, 2) NOT NULL,
            weight DOUBLE PRECISION,
            note CHAR(10),
            placed_at TIMESTAMP,
            CONSTRAINT orders_total_positive CHECK (total > 0),
            FOREIGN KEY (customer_id) REFERENCES shop.customers (id) ON UPDATE RESTRICT
        );

        CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS orders_customer_idx
            ON shop.orders USING btree (customer_id, placed_at DESC NULLS LAST);
        CREATE INDEX orders_tags_idx ON shop.customers USING gin (tags);

        ALTER TABLE shop.orders ADD COLUMN paid_at TIMESTAMP;
        ALTER TABLE shop.orders RENAME COLUMN note TO memo;
        ALTER TABLE shop.orders DROP COLUMN IF EXISTS weight;
        ALTER TABLE shop.orders OWNER TO admin;

        CREATE OR REPLACE VIEW shop.open_orders AS
        SELECT o.id, c.email AS customer, o.total
        FROM shop.orders AS o
        INNER JOIN shop.customers c ON c.id = o.customer_id
        WHERE o.status = 'open' AND o.total BETWEEN 10 AND 1000;

        CREATE MATERIALIZED VIEW shop.daily_totals AS
        SELECT date_trunc('day', placed_at) AS day, sum(total) AS amount
        FROM shop.orders
        GROUP BY 1
        WITH DATA;

        REFRESH MATERIALIZED VIEW CONCURRENTLY shop.daily_totals;

        CREATE OR REPLACE FUNCTION shop.order_total(customer BIGINT, OUT amount NUMERIC)
        RETURNS NUMERIC
        LANGUAGE sql
        STABLE STRICT PARALLEL SAFE
        AS $$
            SELECT coalesce(sum(total), 0) FROM shop.orders WHERE customer_id = $1;
        $$;

        CREATE TRIGGER orders_touch
        BEFORE UPDATE ON shop.orders
        FOR EACH ROW
        EXECUTE FUNCTION shop.touch();

        INSERT INTO shop.customers (email, name, balance)
        VALUES ('ann@example.com', 'Ann', 10.5), ('bob@example.com', NULL, -0)
        ON CONFLICT DO NOTHING
        RETURNING id;

        INSERT INTO shop.orders (customer_id, total)
        SELECT id, 1 FROM shop.customers WHERE active IS NOT NULL;

        UPDATE shop.customers
        SET balance = balance * 1.1 + 2 - 1 / 3 % 2, active = FALSE
        WHERE email LIKE '%@example.com' OR name IN ('Ann', 'Bob') AND NOT active;

        DELETE FROM shop.orders WHERE placed_at < now() - INTERVAL '1 year';

        WITH RECURSIVE ranked AS (
            SELECT
                customer_id,
                total,
                row_number() OVER (PARTITION BY customer_id ORDER BY total DESC) AS position,
                sum(total) OVER (ORDER BY placed_at ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running
            FROM shop.orders
        )
        SELECT DISTINCT
            r.customer_id,
            CASE WHEN r.total > 100 THEN 'big' WHEN r.total <> 0 THEN 'small' ELSE 'zero' END AS size,
            CAST(r.total AS INT) AS whole,
            r.total::TEXT AS label
        FROM ranked r
        LEFT OUTER JOIN shop.customers c ON c.id = r.customer_id
        WHERE r.position <= 3 AND r.running != 0 AND c.name IS NOT NULL
        GROUP BY r.customer_id, r.total
        HAVING count(*) > 1
        UNION ALL
        SELECT id, 'none', 0, '' FROM shop.customers WHERE NOT EXISTS (SELECT 1 FROM shop.orders)
        ORDER BY 1 ASC
        LIMIT 10 OFFSET 5;

        GRANT SELECT, INSERT ON shop.orders TO reporting;
        REVOKE ALL PRIVILEGES ON shop.customers FROM PUBLIC;

        TRUNCATE TABLE import_rows;
        DROP TABLE IF EXISTS import_rows CASCADE;
        VACUUM ANALYZE shop.orders;

        CREATE SEQUENCE IF NOT EXISTS shop.invoice_seq
            INCREMENT BY 1 MINVALUE 1 MAXVALUE 999999 START WITH 1 CACHE 10 CYCLE
            OWNED BY shop.orders.id;
        CREATE ROLE reporting WITH LOGIN PASSWORD 'secret' VALID UNTIL '2027-01-01';
        CREATE TABLE shop.payments (
            id BIGINT GENERATED ALWAYS AS IDENTITY,
            amount MONEY,
            raw BYTEA,
            ip INET,
            receipt XML,
            fee REAL,
            count SMALLINT,
            paid_on TIME,
            period INTERVAL,
            flags BIT(8),
            cents INT GENERATED ALWAYS AS (amount_cents * 100) STORED
        );
        CREATE INDEX payments_ip_idx ON shop.payments USING gist (ip);
        CREATE INDEX payments_id_idx ON shop.payments USING hash (id);
        CREATE INDEX payments_paid_idx ON shop.payments USING brin (paid_on);
        ALTER TABLE shop.payments ENABLE ROW LEVEL SECURITY;
        CREATE POLICY own_payments ON shop.payments AS PERMISSIVE FOR SELECT TO reporting USING (true);
        COPY shop.payments (id, amount) FROM STDIN WITH (FORMAT csv);
        SET TIME ZONE 'UTC';
        EXPLAIN ANALYZE VERBOSE SELECT * FROM shop.payments;
        SELECT p.id, t.tag
        FROM shop.payments p
        CROSS JOIN LATERAL (SELECT unnest(ARRAY['a', 'b']) AS tag) AS t
        FULL JOIN shop.customers c ON TRUE
        RIGHT JOIN shop.orders o2 ON o2.id = p.id
        WHERE c.email SIMILAR TO '%(a|b)%' AND p.id = ANY (ARRAY[1, 2]) AND p.id > SOME (SELECT 1)
        EXCEPT
        SELECT 1, 'x'
        INTERSECT
        SELECT 2, 'y';
        SELECT count(*) FILTER (WHERE amount > 0),
            sum(fee) OVER (ORDER BY paid_on RANGE BETWEEN CURRENT ROW AND UNBOUNDED FOLLOWING EXCLUDE TIES),
            sum(fee) OVER (ORDER BY paid_on GROUPS BETWEEN 1 PRECEDING AND 1 FOLLOWING)
        FROM shop.payments
        WINDOW w AS (PARTITION BY id);
        ALTER SEQUENCE shop.invoice_seq RESTART WITH 100;
        DROP VIEW IF EXISTS shop.open_orders RESTRICT;

        COMMIT;
        """#

    private static let json = #"""
        {
          // Editor settings, as in a .jsonc file.
          "name": "drakkar-shop",
          "version": "1.2.0",
          "private": true,
          "description": "Line one\nLine \"two\" é",
          "main": null,
          "debug": false,
          "port": 8080,
          "ratio": -1.5e3,
          "keywords": ["shop", "orders"],
          "engines": { "node": ">=20" },
          /* Scripts run by npm. */
          "scripts": {
            "build": "tsc -p .",
            "test": "node --test"
          }
        }
        """#

    private static let yaml = #"""
        %YAML 1.2
        %TAG !shop! tag:example.com,2026:
        ---
        # CI pipeline for the shop.
        name: "Shop CI"
        'on':
          push:
            branches: [main, "release/*"]
          pull_request: {types: [opened, 'synchronize'], draft: false}
        defaults: &defaults
          timeout: 30
          retries: 2
          ratio: 0.75
          cache: null
          verbose: true
        jobs:
          build:
            <<: *defaults
            runs-on: macos-15
            env: !!map {"SWIFT_VERSION": "6.2", CC: clang}
            matrix: !shop!matrix
              - arm64
              - x86_64
            steps:
              - uses: actions/checkout@v4
              - run: |
                  swift build -c release
                  swift test
              - name: Notes
                run: >
                  echo "folded
                  text"
            ? complex key
            : complex value
        ...
        """#

    private static let toml = #"""
        # Package manifest for the shop service.
        title = "Shop"
        "quoted key" = 'literal string'
        version = 2
        ratio = 0.75
        hex = 0xDEAD_BEEF
        debug = false
        released = 2026-10-29T13:58:00Z
        local_moment = 2026-10-29T13:58:00
        day = 2026-10-29
        alarm = 07:30:00
        multiline = """
        Line one\tTabbed
        """

        [package]
        name = "shop"
        authors = ["Ann <ann@example.com>", "Bob"]
        server.host = "127.0.0.1"
        inline = { port = 8080, tls = true }

        [[bin]]
        name = "shop-cli"
        path = "src/main.rs"
        """#

    private static let html = ##"""
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Shop &amp; orders</title>
          <link rel="stylesheet" href="/css/shop.css" />
          <style>
            body { margin: 0; }
          </style>
        </head>
        <body class='cart' data-id=42>
          <!-- The cart summary. -->
          <main id="cart">
            <h1>Cart</h1>
            <input type="checkbox" checked disabled>
            <br/>
            <p>Total: <strong>12.50 &euro;</strong></p>
          </main>
          <script type="module">
            document.querySelector("#cart").hidden = false;
          </script>
        </body>
        </html>
        """##

    private static let css = #"""
        @charset "utf-8";
        @import url("reset.css") screen;
        @namespace svg url(http://www.w3.org/2000/svg);

        /* Shop theme. */
        :root {
          --accent: #cc7832;
          --gap: 8px;
        }

        * {
          box-sizing: border-box;
        }

        body > main + footer ~ aside {
          margin: 0 auto !important;
          width: calc(100% - var(--gap) * 2 / 1);
          color: var(--accent);
          font: 1.5em/1.2 "JetBrains Mono", monospace;
        }

        .cart #total::before,
        a[href^="https"],
        a[lang|=en],
        a[class~=link],
        a[href$=".pdf"],
        a[href*=shop],
        input[type="checkbox"]:checked:not(.disabled) {
          content: '\2022';
          opacity: 0.5;
        }

        svg|rect {
          fill: rgb(204 120 50 / 50%);
        }

        .card {
          padding: 4px;

          &:hover {
            transform: scale(1.05) rotate(-2deg);
          }
        }

        @media screen and (min-width: 600px), print and (not (color)), only screen and (orientation: landscape) {
          .cart {
            display: grid;
          }
        }

        @supports (display: grid) or (display: flex) {
          .cart {
            gap: 1rem;
          }
        }

        @keyframes pulse {
          from {
            opacity: 1;
          }
          50% {
            opacity: 0.4;
          }
          to {
            opacity: 1;
          }
        }

        @font-face {
          font-family: "JetBrains Mono";
          src: url("/fonts/JetBrainsMono-Regular.woff2") format("woff2");
        }
        """#

    private static let markdown = #"""
        # Shop

        Release notes
        =============

        Changes since 1.1
        -----------------

        ## Install

        Run the installer with **care** and *patience*, or use `make install`.\
        The line above ends with a hard break; \*stars\* stay literal.

        ### Links

        See the [guide](https://example.com/guide "Shop guide"), the [changelog][log],
        the [faq], an autolink <https://example.com> and ![the logo](/img/logo.png).

        [log]: https://example.com/changelog 'The \'full\' changelog'
        [faq]: /docs/faq.md

        #### Lists

        - first
        - second
          + nested plus
          * nested star

        1. one
        2. two

        1) alpha
        2) beta

        ##### Code

            indented code block
            second line

        ```swift
        let total = items.reduce(0, +)
        ```

        ###### Quote

        > Quoted text
        > continues here.

        ***

        | Name | Price |
        | ---- | ----: |
        | Tea  |  2.50 |
        """#

    private static let jsdoc = #"""
        /**
         * Loads a user by name, as {@link Repo} does.
         * @param {string} name The user name
         * @param {number} [age] The age
         * @returns {User} the user
         * @see Repo
         * @typedef {Object} User
         */
        """#

    private static let javadoc = #"""
        /**
         * Loads a <b>user</b> by {@code id}, see {@link java.base/java.lang.System#getProperty(String key) label}.
         * {@index word description} {@value Repo#LIMIT} {@systemProperty user.home}
         * {@link Repo#find(long)} {@linkplain #cache}
         * {@snippet lang=java :
         *   load(1);
         * }
         * @param <T> the type
         * @param id the user id
         * @return the user
         * @throws IOException if it fails
         * @see "The Java Language Specification"
         * @see <a href="https://example.com/">example</a>
         * @serialField name String the name
         * @since 1.2
         */
        """#
}
