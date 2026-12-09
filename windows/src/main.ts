import { mount } from "svelte";
import "./app.css";
import App from "./App.svelte";

// Opened in a plain browser during development: stand in for the Rust side.
if (import.meta.env.DEV && !("__TAURI_INTERNALS__" in window)) await import("./devmock");

mount(App, { target: document.getElementById("app")! });
