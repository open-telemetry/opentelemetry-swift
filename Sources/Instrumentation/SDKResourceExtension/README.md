# SDK Resource extension

This package captures a number of key data points of an application and generates a Resource object that can be passed to a `TracerProvider`


## Usage 

Use `DefaultResource.get()` to generate an all-in-one resource object.

## Process

`process.pid` is the process identifier. It is constant while the app runs, so it is on the resource rather than on each span. The system reuses identifiers, so it doesn't identify a launch by itself. Telemetry about an earlier launch, such as a crash reported on the next one, carries the identifier of the process that sent it.
