# Paper — Factory Map

A small website that draws the factory as a network map: the process stages
are stations, and the parts' routes are the lines between them. It reads from
the Paper backend and stores nothing of its own.

## Run it

```sh
cd apps/factory-map
npm install
npm run dev          # http://localhost:5199
```

The dev server forwards `/api` to the Paper backend at `http://localhost:18080`.
Point it somewhere else with `PAPER_API=http://host:port npm run dev`.

Sign in with a Paper account. The site signs in as its own kind of device
(`X-Client-Platform: web`), so it does not end your desktop or phone session.

`http://localhost:5199/?sample` opens a made-up factory with no server and no
sign-in, for looking at the drawing.

## What is on the map

The whole chain, in the order a job meets it:

**Orders → Vendors → Reception → Raw store → every process stage →
Finished goods → Dispatch → Clients**

The process stages carry the coloured route lines. The others are *zones*:
each is one existing list read, shows how many records it holds, and opens a
panel listing them. A grey trunk joins the zones to the stages; it is not a
route. A zone whose read is refused still stands on the map and says so.

Zones only count records. Quantities are in different units from one record
to the next, so they are never added up here.

## Where each order is

Every order line is a crate on the 3D floor with its order number, and a row
in the side panel's "Where each order is" list (in all three views). Paper
records an order's place only this finely, so that is what is shown:

| What Paper says | Where the order stands |
|---|---|
| no production run | Orders |
| a run planned, not started | Raw store |
| a run under way | on the production row, as far along as its run's steps are done |
| run completed, nothing delivered | Finished goods |
| part delivered | Dispatch |
| delivered in full | Clients |

A run's steps are its own pipeline's, not the process stages, so an order in
production is placed along the row by how much of its run is done and is not
shown at a named stage.

The page reads Paper again every 20 seconds; an order whose place has changed
rides the chain from where it was to where it is. On first load each one
rides in from the order book. With `?sample` the made-up orders move on by
themselves so this can be seen without a server.

## Three drawings

The switch at the top right picks how the one network is drawn; the choice is
remembered (`?view=3d|floor|metro` picks one for a visit).

- **3D** — a scene built from real models: a machine for every stage,
  conveyors between neighbours, a coloured ribbon for every line, robot arms
  and crates. Drag to turn, scroll to zoom, right-drag to move. Which machine
  model stands for which stage is only variety: Paper does not say what kind
  of thing a stage is.

- **Floor** — the factory seen from above and to one side: a machine block per
  stage, a conveyor stripe per line, an aisle for a line that skips machines,
  a marked-out empty bay for a stage nothing is routed through. Crates behind
  a machine are only for the eye; the exact count is on its label.
- **Metro** — the same thing flat, as a metro map.

## The models

`public/kit/` holds sixteen models and one texture from Kenney's **Factory
Kit 3.0** (www.kenney.nl), licensed Creative Commons Zero — free for any use,
credit not required. The licence text is `public/kit/License.txt`. The full
kit has 143 models (pipes, cranes, catwalks, walls, screens); copy more in
from its `Models/GLB format` folder as they are needed.

## What it reads

| Read | For |
|---|---|
| `GET /api/process-stages/network` | the stage master and each part's standing route (the active one, else the newest draft) |
| `GET /api/items`, `/api/machines`, `/api/dies` | names only; if one cannot be read the map shows ids |
| `GET /api/orders` | Orders: order lines, by status |
| `GET /api/orders/fulfilment`, `/api/orders/:orderNo/pipeline-runs` | where each order is: its run's state, steps done, and what is delivered |
| `GET /api/vendors`, `/api/clients` | Vendors and Clients |
| `GET /api/challans`, `/api/delivery-challans` | Reception and Dispatch: challans, by status |
| `GET /api/inventory/overview` | Raw store: materials, by state, and the stock health counts |
| `GET /api/production-runs/completed` | Finished goods: completed runs |

## What it does not show

Material moving. A production run follows a pipeline template and does not
record which process stage it is at, so there is nothing truthful to animate
yet. The map shows routing as authored.

## Layout of the code

| File | What it holds |
|---|---|
| `src/network.ts` | routes grouped into lines, stations and what stops at them |
| `src/layout.ts` | where stations and lines sit; lanes for lines that skip a station |
| `src/map.ts` | the Metro drawing: SVG lines, stations as buttons, the line colours |
| `src/floor.ts` | the Floor drawing: its own flat layout, then the isometric picture |
| `src/floor3d.ts` | the 3D scene (three.js): models, ribbons, camera, picking, names laid over it |
| `src/main.ts` | sign-in, the page and the side panel |
| `src/api.ts` | the backend reads |
| `src/sample.ts` | the made-up factory behind `?sample` |

`npm test` runs the grouping and layout tests; `npm run build` type-checks and
builds to `dist/`.
