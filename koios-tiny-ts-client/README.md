# koios-tiny-ts-client

TypeScript client for XRAY/Graph Koios Tiny and the public Koios REST API.

## Installation

```sh
yarn add cardano-koios-client
```

or

```sh
npm i cardano-koios-client
```

## Usage

```ts
import KoiosClient from "cardano-koios-client"

const client = KoiosClient("https://graph.xray.app/output/services/koios/mainnet/api/v1")

const app = async () => {
  const tip = await client.GET("/tip")

  if (tip.data) {
    console.log(tip.data?.[0]?.block_no)
  }

  if (tip.error) {
    console.error(tip.error)
  }
}

app()
```

## Advanced Usage

The client supports custom headers, query parameters, and request cancellation through `AbortSignal`.

## Schema

Regenerate the OpenAPI client schema with:

```sh
yarn schema
```

This downloads the Koios OpenAPI spec from XRAY/Graph and writes `src/schema/schema.ts`. To generate
from another spec, pass a URL or a local JSON file: `yarn schema ./openapi.json`.

The generator normalizes the spec before converting it, so the output needs no manual edits:

- Nullable fields written as `anyOf: [{ type: X }, { type: "null" }]` keep their item and property
  types.
- Schemas with `items` or `properties` but no `type` get the missing type.
- References into another schema's fields are inlined, so nullable parents don't break the types.
- Free-form JSON objects (metadata, datums, cost models) are typed `Record<string, unknown>`.

Do not edit `schema.ts` by hand: regenerate it instead.

## API URLs

Managed by XRAY/Network:

```text
https://graph.xray.app/output/services/koios/mainnet/api/v1
https://graph.xray.app/output/services/koios/preprod/api/v1
https://graph.xray.app/output/services/koios/preview/api/v1
```

Managed by the Cardano community:

```text
https://api.koios.rest/api/v1
https://preprod.koios.rest/api/v1
https://preview.koios.rest/api/v1
https://guild.koios.rest/api/v1
```
