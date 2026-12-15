import Core
import Testing
@testable import Syntax

/// Извлечение символов на настоящих грамматиках: определения и использования по языкам (D1, D2, D3).
@Suite struct SymbolExtractorTests {
    private func extract(_ path: RepoPath, _ text: String) async -> [SymbolOccurrence] {
        await TreeSitterSymbolExtractor().occurrences(in: text, path: path)
    }

    private func has(
        _ items: [SymbolOccurrence], _ role: SymbolRole, _ kind: SymbolKind, _ name: String, line: Int? = nil,
        container: String? = nil
    ) -> Bool {
        items.contains {
            $0.role == role && $0.kind == kind && $0.name == name && (line == nil || $0.line == line)
                && (container == nil || $0.container == container)
        }
    }

    @Test func supportedLanguages() {
        let extractor = TreeSitterSymbolExtractor()
        for name in ["a.php", "a.ts", "a.tsx", "a.js", "a.jsx", "a.go", "a.rs", "a.py", "a.swift"] {
            #expect(extractor.supports(RepoPath(name)), "\(name)")
        }
        for name in ["a.html", "a.css", "a.md", "a.yml", "a.sh", "Makefile", "a.txt"] {
            #expect(!extractor.supports(RepoPath(name)), "\(name)")
        }
    }

    @Test func php() async {
        let text = """
        <?php
        namespace App\\Models;
        const TOP = 1;
        define('LEGACY', 2);
        interface Shape { public function area(): float; }
        trait Loggable { public function log($m) { echo $m; } }
        class User extends Base implements Shape {
            const ROLE = 'admin';
            public $name;
            public function area(): float {
                $o = new User(1);
                $o->area();
                User::build($this->name);
                $x = 5;
                $x = $x + 1;
                return self::ROLE . TOP . helper($x);
            }
            public static function build($a) { return $a; }
        }
        function helper($v) { return $v; }
        """
        let r = await extract("a.php", text)
        #expect(has(r, .definition, .namespace, "App\\Models"))
        #expect(has(r, .definition, .constant, "TOP", line: 3))
        #expect(has(r, .definition, .constant, "LEGACY", line: 4))
        #expect(has(r, .definition, .interface, "Shape"))
        #expect(has(r, .definition, .trait, "Loggable"))
        #expect(has(r, .definition, .class, "User"))
        #expect(has(r, .definition, .constant, "ROLE", container: "User"))
        #expect(has(r, .definition, .property, "name", container: "User"))
        #expect(has(r, .definition, .method, "area", line: 10, container: "User"))
        #expect(has(r, .definition, .function, "helper"))
        // Использования: new A, $o->m(), A::m(), константа, функция.
        #expect(has(r, .reference, .class, "User", line: 11))
        #expect(has(r, .reference, .method, "area", line: 12))
        #expect(has(r, .reference, .class, "User", line: 13))
        #expect(has(r, .reference, .method, "build", line: 13))
        #expect(has(r, .reference, .property, "name", line: 13))
        #expect(has(r, .reference, .constant, "ROLE", line: 16))
        #expect(has(r, .reference, .constant, "TOP", line: 16))
        #expect(has(r, .reference, .function, "helper", line: 16))
        #expect(has(r, .reference, .class, "Base", line: 7))
        // Локальная переменная: имя без `$`, область — строки метода.
        let x = r.filter { $0.name == "x" }
        #expect(x.count == 4)
        #expect(x.allSatisfy { $0.kind == .variable && $0.scopeLines == 10 ... 17 })
        #expect(x.filter { $0.role == .definition }.map(\.line) == [14])
        let parameter = r.first { $0.name == "a" && $0.role == .definition }
        #expect(parameter?.scopeLines == 18 ... 18)
    }

    @Test func typescript() async {
        let text = """
        export interface Shape { area(): number; name: string }
        export abstract class Base {}
        export class User extends Base implements Shape {
          name = "x";
          area(): number { const t = 1; return t + 1; }
        }
        export enum Color { Red, Green }
        type Id = string;
        const LIMIT = 10;
        export const make = (n: number): User => new User();
        function run(u: User, k = 2) { const q = u.area(); return q + k + LIMIT; }
        namespace NS { export const z = 1 }
        make(3);
        """
        let r = await extract("a.ts", text)
        #expect(has(r, .definition, .interface, "Shape"))
        #expect(has(r, .definition, .method, "area", line: 1, container: "Shape"))
        #expect(has(r, .definition, .class, "Base"))
        #expect(has(r, .definition, .class, "User"))
        #expect(has(r, .definition, .property, "name", line: 4, container: "User"))
        #expect(has(r, .definition, .method, "area", line: 5, container: "User"))
        #expect(has(r, .definition, .enum, "Color"))
        #expect(has(r, .definition, .constant, "Red", container: "Color"))
        #expect(has(r, .definition, .type, "Id"))
        #expect(has(r, .definition, .constant, "LIMIT"))
        #expect(has(r, .definition, .function, "make"))
        #expect(has(r, .definition, .function, "run"))
        #expect(has(r, .definition, .namespace, "NS"))
        #expect(has(r, .reference, .class, "Base", line: 3))
        #expect(has(r, .reference, .class, "User", line: 10))
        #expect(has(r, .reference, .method, "area", line: 11))
        #expect(has(r, .reference, .constant, "LIMIT", line: 11))
        #expect(has(r, .reference, .function, "make", line: 13))
        #expect(has(r, .reference, .type, "Shape", line: 3))
        // Локальные переменные.
        let q = r.filter { $0.name == "q" }
        #expect(q.map(\.role) == [.definition, .reference])
        #expect(q.allSatisfy { $0.scopeLines == 11 ... 11 && $0.kind == .variable })
        // Определение класса не дублируется ссылкой на тип.
        #expect(r.filter { $0.name == "Base" && $0.line == 2 }.count == 1)
    }

    @Test func tsx() async {
        let r = await extract("a.tsx", "export function App() { const n = 1; return <div>{n}</div>; }\nApp();\n")
        #expect(has(r, .definition, .function, "App", line: 1))
        #expect(has(r, .reference, .function, "App", line: 2))
        #expect(r.filter { $0.name == "n" }.count == 2)
    }

    @Test func javascript() async {
        let text = """
        class Animal { speak() { return 1; } }
        class Dog extends Animal { speak() { return super.speak(); } }
        const LIMIT = 3;
        function run(a, b) { const c = a + b; let d = c; d = d + LIMIT; return new Dog().speak() + d; }
        const f = (x) => x * 2;
        f(2);
        """
        let r = await extract("a.js", text)
        #expect(has(r, .definition, .class, "Animal"))
        #expect(has(r, .definition, .method, "speak", line: 2, container: "Dog"))
        #expect(has(r, .reference, .class, "Animal", line: 2))
        #expect(has(r, .definition, .constant, "LIMIT"))
        #expect(has(r, .reference, .constant, "LIMIT", line: 4))
        #expect(has(r, .definition, .function, "run"))
        #expect(has(r, .definition, .function, "f"))
        #expect(has(r, .reference, .function, "f", line: 6))
        #expect(has(r, .reference, .class, "Dog", line: 4))
        #expect(has(r, .reference, .method, "speak", line: 4))
        // Локальная переменная d: одно определение, три использования, область — функция.
        let d = r.filter { $0.name == "d" }
        #expect(d.filter { $0.role == .definition }.count == 1)
        #expect(d.filter { $0.role == .reference }.count == 3)
        #expect(d.allSatisfy { $0.scopeLines == 4 ... 4 })
    }

    @Test func goLanguage() async {
        let text = """
        package main
        type Shape interface { Area() float64 }
        type Rect struct { W float64 }
        const Max = 3
        func (r Rect) Area() float64 { return r.W }
        func Run(s Shape) { s.Area(); Run(Rect{W: 1}) }
        """
        let r = await extract("a.go", text)
        #expect(has(r, .definition, .namespace, "main"))
        #expect(has(r, .definition, .interface, "Shape"))
        #expect(has(r, .definition, .class, "Rect"))
        #expect(has(r, .definition, .property, "W", container: "Rect"))
        #expect(has(r, .definition, .constant, "Max"))
        #expect(has(r, .definition, .method, "Area", line: 5))
        #expect(has(r, .definition, .function, "Run"))
        #expect(has(r, .reference, .method, "Area", line: 6))
        #expect(has(r, .reference, .function, "Run", line: 6))
        #expect(has(r, .reference, .type, "Rect", line: 6))
        #expect(has(r, .reference, .type, "Shape", line: 6))
    }

    @Test func rust() async {
        let text = """
        mod util { pub fn help() {} }
        struct Point { x: i32 }
        enum Kind { A, B }
        trait Draw { fn draw(&self); }
        impl Draw for Point { fn draw(&self) { util::help(); } }
        const MAX: i32 = 1;
        fn main() { let p = Point { x: 1 }; p.draw(); main(); }
        """
        let r = await extract("a.rs", text)
        #expect(has(r, .definition, .namespace, "util"))
        #expect(has(r, .definition, .function, "help", container: "util"))
        #expect(has(r, .definition, .class, "Point"))
        #expect(has(r, .definition, .enum, "Kind"))
        #expect(has(r, .definition, .trait, "Draw"))
        #expect(has(r, .definition, .method, "draw", line: 5, container: "Point"))
        #expect(has(r, .definition, .constant, "MAX"))
        #expect(has(r, .definition, .function, "main"))
        #expect(has(r, .reference, .method, "draw", line: 7))
        #expect(has(r, .reference, .function, "main", line: 7))
        #expect(has(r, .reference, .function, "help", line: 5))
        #expect(has(r, .reference, .type, "Point", line: 7))
    }

    @Test func python() async {
        let text = """
        LIMIT = 3
        class Animal:
            legs = 4
            def speak(self):
                return self.legs
        class Dog(Animal):
            pass
        def helper(x):
            d = Dog()
            d.speak()
            return helper(x)
        """
        let r = await extract("a.py", text)
        #expect(has(r, .definition, .constant, "LIMIT"))
        #expect(has(r, .definition, .class, "Animal"))
        #expect(has(r, .definition, .method, "speak", container: "Animal"))
        #expect(has(r, .definition, .property, "legs", container: "Animal"))
        #expect(has(r, .definition, .function, "helper"))
        #expect(has(r, .reference, .class, "Animal", line: 6))
        #expect(has(r, .reference, .class, "Dog", line: 9))
        #expect(has(r, .reference, .method, "speak", line: 10))
        #expect(has(r, .reference, .function, "helper", line: 11))
    }

    @Test func swift() async {
        let text = """
        protocol Shape { func area() -> Double }
        struct Rect: Shape {
            var w: Double
            func area() -> Double { return w }
        }
        enum Kind { case a, b }
        typealias ID = Int
        let limit = 3
        func run(_ s: Shape, count: Int) -> Double {
            let r = Rect(w: 1)
            var total = r.area()
            total = total + Double(count)
            return total + s.area()
        }
        """
        let r = await extract("a.swift", text)
        #expect(has(r, .definition, .interface, "Shape"))
        #expect(has(r, .definition, .class, "Rect"))
        #expect(has(r, .definition, .property, "w", container: "Rect"))
        #expect(has(r, .definition, .method, "area", line: 4, container: "Rect"))
        #expect(has(r, .definition, .constant, "a", container: "Kind"))
        #expect(has(r, .definition, .type, "ID"))
        #expect(has(r, .definition, .constant, "limit"))
        #expect(has(r, .definition, .function, "run"))
        #expect(has(r, .reference, .class, "Rect", line: 10))
        #expect(has(r, .reference, .method, "area", line: 11))
        #expect(has(r, .reference, .method, "area", line: 13))
        // Локальные переменные: параметр, let и var с областью — функция.
        let total = r.filter { $0.name == "total" }
        #expect(total.filter { $0.role == .definition }.count == 1)
        #expect(total.count == 4)
        #expect(total.allSatisfy { $0.scopeLines == 9 ... 14 })
        #expect(has(r, .definition, .variable, "count"))
    }

    @Test func memberAccessIsNotALocalReference() async {
        let text = "struct A {\n    var name: String\n    init(name: String) { self.name = name; g(name: name) }\n}\n"
        let r = await extract("a.swift", text)
        #expect(has(r, .reference, .property, "name", line: 3))
        let locals = r.filter { $0.name == "name" && $0.kind == .variable }
        #expect(locals.map(\.role) == [.definition, .reference, .reference])
    }

    @Test func positionsAreUTF16() async {
        // Эмодзи занимает две единицы UTF-16: колонка считается в них.
        let r = await extract("a.js", "const s = '😀'; function go() {}\n")
        let go = r.first { $0.name == "go" }
        #expect(go?.line == 1)
        #expect(go?.column == 25)
        #expect(go?.length == 2)
    }

    @Test func skipsHugeFilesAndMinifiedLines() async {
        let extractor = TreeSitterSymbolExtractor(maxBytes: 100, maxLineLength: 50)
        #expect(await extractor.occurrences(in: "function a() {}\n" + String(repeating: "// x\n", count: 30), path: "a.js").isEmpty)
        let line = "function a() {}" + String(repeating: " ", count: 60) + "\n"
        let narrow = TreeSitterSymbolExtractor(maxBytes: 1000, maxLineLength: 50)
        #expect(await narrow.occurrences(in: line, path: "a.js").isEmpty)
        #expect(await TreeSitterSymbolExtractor().occurrences(in: "function a() {}\n", path: "a.js").count == 1)
    }

    @Test func unsupportedFileGivesNothing() async {
        #expect(await extract("a.html", "<a>x</a>").isEmpty)
    }

    @Test func runsOffTheMainThread() async {
        // Вызов с главного актора не блокирует его разбором: метод изолирован на акторе извлекателя.
        let result = await Task { @MainActor in
            await TreeSitterSymbolExtractor().occurrences(in: "function a() {}", path: "a.js")
        }.value
        #expect(result.count == 1)
    }
}
