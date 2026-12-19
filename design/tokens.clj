#!/usr/bin/env bb
;; Iris's design tokens (tokens.edn) into the browser's Odin and the website's CSS.
;;   bb design/tokens.clj          write both files
;;   bb design/tokens.clj check    fail when either file is not what tokens.edn makes (CI)
(ns tokens
  (:require [clojure.edn :as edn]
            [clojure.java.io :as io]
            [clojure.string :as str]))

(def root (-> *file* io/file .getCanonicalFile .getParentFile .getParentFile))
(defn path [& xs] (str (apply io/file root xs)))

(def tokens (edn/read-string (slurp (path "design" "tokens.edn"))))

(defn rgb
  "#rrggbb as three floats from 0 to 1"
  [hex]
  (let [h (subs hex 1)]
    (mapv #(/ (Integer/parseInt (subs h % (+ % 2)) 16) 255.0) [0 2 4])))

(defn f3 [x] (format "%.4f" (double x)))

(defn odin-color
  ([hex] (odin-color hex 1.0))
  ([hex a] (let [[r g b] (rgb hex)] (str "{" (f3 r) ", " (f3 g) ", " (f3 b) ", " (f3 a) "}"))))

(defn snake [k] (str/replace (name k) "-" "_"))

(defn odin []
  (let [{:keys [surface ink accents containers radius motion font]} tokens]
    (str/join
     "\n"
     (concat
      ["// Made by design/tokens.clj from design/tokens.edn: do not edit."
       "// bb design/tokens.clj writes it again; CI checks it is up to date."
       "package iris"
       ""
       "Tokens :: struct {"]
      (for [k (concat (keys surface) (keys ink)) :when (not (str/ends-with? (name k) "alpha"))]
        (str "\t" (snake k) ": [4]f32,"))
      ["\twindow_alpha: f32,"
       "\tcard_alpha: f32,"
       "}"
       ""
       "TOKENS :: Tokens{"]
      (for [[k v] surface :when (string? v)] (str "\t" (snake k) " = " (odin-color v) ","))
      (for [[k v] ink] (str "\t" (snake k) " = " (odin-color v) ","))
      [(str "\twindow_alpha = " (f3 (:window-alpha surface)) ",")
       (str "\tcard_alpha = " (f3 (:card-alpha surface)) ",")
       "}"
       ""
       "Accent :: struct {"
       "\tid, name: string,"
       "\tbase, soft, strong: [4]f32,"
       "}"
       ""
       (str "@(rodata) ACCENTS := [" (count accents) "]Accent{")]
      (for [{:keys [id name base soft strong]} accents]
        (str "\t{id = \"" (clojure.core/name id) "\", name = \"" name "\", base = " (odin-color base) ", soft = " (odin-color soft) ", strong = " (odin-color strong) "},"))
      ["}"
       ""
       (str "@(rodata) CONTAINER_COLORS := [" (count containers) "]string{" (str/join ", " (map #(str "\"" % "\"") containers)) "}")
       (str "PRIVATE_COLOR :: [4]f32" (odin-color (:private tokens)))
       (str "TEMPORARY_COLOR :: [4]f32" (odin-color (:temporary tokens)))
       ""]
      (for [[k v] radius] (str "RADIUS_" (str/upper-case (snake k)) " :: f32(" v ")"))
      [""]
      (for [[k v] motion] (str "MOTION_" (str/upper-case (snake k)) " :: f64(" v ")"))
      [""
       (str "FONT_FAMILY :: \"" (:family font) "\"")
       (str "FONT_UI :: f32(" (:ui font) ")")
       (str "FONT_SMALL :: f32(" (:small font) ")")
       (str "FONT_TITLE :: f32(" (:title font) ")")
       ""]))))

(defn css []
  (let [{:keys [surface ink accents containers radius font]} tokens
        purple (first accents)]
    (str/join
     "\n"
     (concat
      ["/* Made by design/tokens.clj from design/tokens.edn: do not edit. */"
       ":root {"]
      (for [[k v] surface :when (string? v)] (str "  --" (name k) ": " v ";"))
      (for [[k v] ink] (str "  --ink-" (name k) ": " v ";"))
      [(str "  --accent: " (:base purple) ";")
       (str "  --accent-soft: " (:soft purple) ";")
       (str "  --accent-strong: " (:strong purple) ";")]
      (map-indexed (fn [i c] (str "  --container-" i ": " c ";")) containers)
      (for [[k v] radius] (str "  --radius-" (name k) ": " v "px;"))
      [(str "  --font: \"" (:family font) "\", system-ui, sans-serif;")
       "}"]
      (for [{:keys [id base soft strong]} accents]
        (str "[data-accent=\"" (name id) "\"] { --accent: " base "; --accent-soft: " soft "; --accent-strong: " strong "; }"))
      [""]))))

(def outputs {(path "linux" "src" "tokens_gen.odin") odin
              (path "site" "tokens.css") css})

(let [check? (= "check" (first *command-line-args*))
      stale (atom [])]
  (doseq [[f make] outputs]
    (let [want (make)]
      (if check?
        (when (not= want (when (.exists (io/file f)) (slurp f))) (swap! stale conj f))
        (do (spit f want) (println "wrote" f)))))
  (when (seq @stale)
    (binding [*out* *err*] (println "out of date (run bb design/tokens.clj):" (str/join " " @stale)))
    (System/exit 1)))
