import React from "react";
import ReactDOM from "react-dom/client";
import { App } from "./web/App";
import { Workbench } from "./web/workbench/Workbench";
import "@fontsource/ibm-plex-sans-kr/400.css";
import "@fontsource/ibm-plex-sans-kr/600.css";
import "@fontsource/ibm-plex-mono/400.css";
import "@fontsource/ibm-plex-mono/500.css";
import "./web/styles.css";

const params = new URLSearchParams(window.location.search);
const root = document.getElementById("root")!;
ReactDOM.createRoot(root).render(<React.StrictMode>{params.has("v1") ? <App /> : <Workbench />}</React.StrictMode>);
