# Charting the Tides with SwiftUI

By Mara Quinn

Tide charts look simple until you try to draw one. This post walks through a small [SwiftUI][1] app that plots a day of predictions from a public [tide API][2].

(image: A tide chart with two highs and two lows)

## Fetching the data

The API returns one reading every six minutes. Use `URLSession` with `async`/`await`:

```swift
let (data, _) = try await URLSession.shared.data(from: url)
let readings = try JSONDecoder().decode([Reading].self, from: data)
```

See the [SwiftUI tag][1] for more, and the [API reference][2] for parameters.

## Parameters

| Name | Meaning |
| --- | --- |
| station | Station id |
| date | Day to fetch |

## Drawing the chart

- Use Charts for the line.
- Mark the high and low tides.

Thanks for reading. Questions? Email me or like this post.
